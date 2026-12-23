import 'dart:async';

/// 不跨任务共享 Future 链的异步互斥锁。
///
/// 设计约束：
/// - 无竞争时 `run` 直接在**当前调用者的 Zone** 同步进入 `body`。
///   不经过 `Future.then` 或异步 `Completer.complete`，避免 Future 链的
///   创建 Zone（例如测试 `setUp` 的真实时钟 Zone）与后续任务执行 Zone
///   （例如 `testWidgets` 的 `FakeAsync` 假时钟 Zone）不一致时，把任务内
///   `await` 的恢复微任务排进无人冲刷的 `FakeAsync` 微任务队列而永久死锁。
/// - 有竞争时，排队者只挂起自己的协程，并把一个在**等待者自己 Zone** 创建的
///   `Completer.sync()` 放进等待队列；释放锁时按 FIFO 顺序同步移交所有权。
/// - 避免「释放锁唤醒等待者后，被唤醒者尚未恢复时新请求插队」的竞态：
///   释放时若有等待者，直接把锁所有权移交给队首并保持 `_locked == true`，
///   被唤醒者恢复后直接执行 `body`（不再重复加锁），结束后在 `finally` 中
///   继续向下一等待者移交或解锁。
final class AsyncMutex {
  bool _locked = false;
  final List<Completer<void>> _waiters = <Completer<void>>[];

  /// 在锁保护下执行 [body]；同一时刻最多只有一个 `body` 在执行。
  Future<T> run<T>(Future<T> Function() body) async {
    if (_locked) {
      final waiter = Completer<void>.sync();
      _waiters.add(waiter);
      await waiter.future;
      // 醒来时锁所有权已由上一个持有者移交给本协程（_locked 仍为 true）。
      try {
        return await body();
      } finally {
        _handOffOrUnlock();
      }
    }
    _locked = true;
    try {
      return await body();
    } finally {
      _handOffOrUnlock();
    }
  }

  void _handOffOrUnlock() {
    while (_waiters.isNotEmpty) {
      final next = _waiters.removeAt(0);
      if (next.isCompleted) continue;
      next.complete();
      return;
    }
    _locked = false;
  }
}
