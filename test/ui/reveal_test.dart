import 'dart:io';

import 'package:local_transfer/ui/reveal.dart';
import 'package:test/test.dart';

void main() {
  // "Show me where that file went" is answered by opening its folder, and the
  // folder is worked out here rather than by the shell. The one answer worth
  // pinning down is the *refusal*: a path with no directory part resolves to the
  // process's working directory, and opening that would be opening a folder
  // nobody asked about.
  group('folderOf', () {
    final sep = Platform.pathSeparator;

    test('names the folder a file sits in', () {
      expect(
        folderOf(['some', 'inbox', 'photo.png'].join(sep)),
        ['some', 'inbox'].join(sep),
      );
    });

    test('a bare file name names no folder', () {
      expect(
        folderOf('photo.png'),
        isNull,
        reason: 'its folder would be wherever the app was launched from',
      );
    });

    test('an empty path names no folder', () {
      expect(folderOf(''), isNull);
    });

    test('a file in a nested folder names the folder beside it', () {
      expect(folderOf(['a', 'b', 'c.png'].join(sep)), ['a', 'b'].join(sep));
    });
  });

  // `explorer` is the one consumer of a path that will not read it as a string:
  // it parses `/` as the start of a switch of its own, so the folder has to be
  // spelled its way before it goes out.
  group('explorerArgument', () {
    test('a slash-spelled folder becomes the one Explorer expects', () {
      expect(
        explorerArgument(r'C:\Users\me/Downloads/LocalTransfer'),
        r'C:\Users\me\Downloads\LocalTransfer',
      );
    });

    test('a folder already spelled for Windows is left alone', () {
      expect(explorerArgument(r'D:\inbox'), r'D:\inbox');
    });

    test('a whole path end to end: a received file resolves to its folder', () {
      // The shape the app actually builds for a received file: the folder comes
      // from `defaultIncomingDirectory` (joined with `/`) and the name from
      // `incomingPathFor` (joined with the host separator). Explorer given that
      // folder verbatim reads `C:` and two switches, and opens Documents.
      final received = [
        'C:/Users/me/Downloads/LocalTransfer',
        'report.bin',
      ].join(Platform.pathSeparator);
      final folder = folderOf(received);
      expect(folder, isNotNull);
      expect(explorerArgument(folder!), r'C:\Users\me\Downloads\LocalTransfer');
    });
  });

  // On Windows the file itself is selected, not just its folder shown: the
  // argument is `/select,` with the same slash conversion applied to the path
  // — and applied *before* the prefix, because `explorerArgument` on the whole
  // token would read the switch's own `/` as a path separator to convert.
  group('explorerSelectArgument', () {
    test('selects the file, with the path spelled for Explorer', () {
      expect(
        explorerSelectArgument(
          [
            'C:/Users/me/Downloads/LocalTransfer',
            'report.bin',
          ].join(Platform.pathSeparator),
        ),
        r'/select,C:\Users\me\Downloads\LocalTransfer\report.bin',
      );
    });

    test('a path with a space stays inside the one token', () {
      // `/select,` and its argument are a single argument, so a space in the
      // path is quoting's problem to wrap whole — the pairing the earlier
      // decision feared losing is never two arguments to begin with.
      expect(
        explorerSelectArgument(r'C:\Users\me\My Documents\a b.png'),
        r'/select,C:\Users\me\My Documents\a b.png',
      );
    });

    test('the switch itself is never slash-converted', () {
      // `explorerArgument` on the whole token would turn `/select,` into
      // `\select,` — a switch Explorer was never sent.
      expect(explorerSelectArgument(r'D:\inbox\f.bin'), startsWith('/select,'));
      expect(
        explorerSelectArgument(r'D:\inbox\f.bin'),
        isNot(contains(r'\select,')),
      );
    });
  });
}
