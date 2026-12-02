import 'dart:io';

/// The file manager this Device shows a file in — its folder opened, with the
/// file itself selected where the platform's file manager can be asked to
/// select one.
///
/// A class rather than a bare function for the same reason the composer's
/// `FilePicker` is one: opening the folder hands over to the operating system's
/// shell, which runs outside Flutter's event loop. A widget test that drove the
/// real thing would launch an Explorer window on the machine running the suite —
/// a side effect with no bearing on what the test asserts. `RevealResolution`
/// (in `system_reveal.dart`, beside the platform channel it needs on Android)
/// is the substitution point: production leaves the field alone and gets
/// `SystemRevealer`, and a test sets it, drives the flow through a stand-in,
/// and clears it again in a `tearDown`.
///
/// This file stays free of Flutter imports on purpose: `test/ui/reveal_test.dart`
/// runs under plain `dart test`, which cannot load `dart:ui`.
abstract interface class Revealer {
  /// Shows [path] to the user in this machine's file manager — the file
  /// itself selected where the platform's file manager can be asked to
  /// select one — and answers whether it managed to.
  Future<bool> reveal(String path);
}

/// The one argument [folder] becomes on `explorer`'s command line.
///
/// **Explorer reads every `/` in an argument as one of its own switches.**
/// `/e`, `/select` and `/root` are the ones it documents, and it resolves the
/// argument first and the switches after: `C:/Users/me/Downloads` is read as the
/// drive `C:` followed by two switches nobody sent, no path token is left, and
/// Explorer opens its *fallback* folder — the user's Documents — without saying
/// so. Only `/` is affected; `\` is what it expects, and it is also what a path
/// typed into Explorer's own address bar arrives as.
///
/// That rule would not matter if the folder were always spelled with `\`, but it
/// is not: the folder this app fills in by default is built with `/`, because
/// paths in this project are joined the same way on every platform (see
/// `defaultIncomingDirectory`, which has to answer for Android with the same
/// function). So the conversion belongs here, at the one place a path stops
/// being a Dart string and becomes an argument to somebody else's parser — and
/// it covers a folder the user typed with `/` into the accept dialog as well,
/// which no amount of care in the path builders would have.
///
/// Only the argument is converted. The folder itself goes on being the string
/// the rest of the app uses, because `\` is not a fact about the folder, it is a
/// fact about Explorer.
String explorerArgument(String folder) => folder.replaceAll('/', r'\');

/// The one argument [path] becomes on `explorer`'s command line when the file
/// itself is to be selected in its folder, rather than the folder merely
/// opened.
///
/// `/select,` and the path share a single token — Explorer reads the switch
/// and its argument out of the same argument — so the pair goes out as one
/// entry, and the quoting a launcher adds around an argument containing a
/// space wraps the pair whole rather than splitting it. That is the shape
/// `Process.run` already produces for a single list entry, which is why the
/// rejection this switch once carried (see
/// `2026-10-09-images-arrive-on-their-own-and-a-file-can-be-shown-in-its-folder`)
/// does not apply: nothing here is ever two arguments for a quoting layer to
/// pull apart.
///
/// [explorerArgument] runs on the path alone, before the prefix is added:
/// applied to the whole token it would read the `/` of `/select,` itself as
/// one of Explorer's switches and spell the switch `\select,`.
String explorerSelectArgument(String path) =>
    '/select,${explorerArgument(path)}';

/// The folder [path] names a file inside, or null when it names no folder.
///
/// On Windows this is no longer what `explorer` is asked to open — the file
/// itself is selected there (see [explorerSelectArgument]) — but the answer
/// is still needed twice over: a bare name resolves to `.`, this process's
/// working directory, and selecting inside a folder nobody asked about is
/// wrong on every platform; and on Android the folder is still the only thing
/// a file manager can be handed (see `system_reveal.dart`).
///
/// A bare name — `photo.png`, with no directory part at all — resolves to `.`,
/// which is this process's working directory rather than anything the user
/// chose. Answering null for it is what lets the caller report that it could
/// not, rather than opening a folder nobody asked about.
String? folderOf(String path) {
  if (path.isEmpty) return null;
  final parent = File(path).parent.path;
  if (parent.isEmpty || parent == '.' || parent == path) return null;
  return parent;
}
