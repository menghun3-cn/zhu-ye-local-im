import 'dart:async';

import 'package:local_transfer/core/util/async_mutex.dart';
import 'package:test/test.dart';

void main() {
  group('AsyncMutex', () {
    test('无竞争时在调用者当前 Zone 同步进入任务体', () async {
      final mutex = AsyncMutex();
      var entered = false;
      final future = mutex.run(() async {
        entered = true;
        return 42;
      });
      expect(entered, isTrue, reason: 'AsyncMutex 不得经由 Future.then 延迟首次进入');
      expect(await future, 42);
    });

    test('并发任务严格串行且按 FIFO 顺序执行，互不重叠', () async {
      final mutex = AsyncMutex();
      final order = <int>[];
      var inFlight = 0;
      var maxInFlight = 0;

      Future<int> worker(int id, int delayMs) {
        return mutex.run(() async {
          inFlight++;
          if (inFlight > maxInFlight) maxInFlight = inFlight;
          order.add(id);
          await Future<void>.delayed(Duration(milliseconds: delayMs));
          order.add(id + 100);
          inFlight--;
          return id;
        });
      }

      final results = await Future.wait([
        worker(1, 30),
        worker(2, 5),
        worker(3, 5),
        worker(4, 5),
      ]);

      expect(results, [1, 2, 3, 4]);
      expect(maxInFlight, 1);
      expect(order, [1, 101, 2, 102, 3, 103, 4, 104]);
    });

    test('前一个任务抛错后锁仍然释放，后续任务正常执行', () async {
      final mutex = AsyncMutex();
      await expectLater(
        mutex.run<void>(() async => throw StateError('boom')),
        throwsStateError,
      );
      expect(await mutex.run(() async => 'ok'), 'ok');
    });

    test('排队等待者同步唤醒移交锁时，新到请求不能插队', () async {
      final mutex = AsyncMutex();
      final releaseFirst = Completer<void>();
      final order = <String>[];

      final first = mutex.run<void>(() async {
        order.add('first:start');
        await releaseFirst.future;
        order.add('first:end');
      });
      final second = mutex.run<void>(() async {
        order.add('second');
      });

      // 在释放锁之前立即排入第三个请求：它必须排在已被唤醒的 second 之后。
      releaseFirst.complete();
      final third = mutex.run<void>(() async {
        order.add('third');
      });

      await Future.wait([first, second, third]);
      expect(order, ['first:start', 'first:end', 'second', 'third']);
    });
  });
}
