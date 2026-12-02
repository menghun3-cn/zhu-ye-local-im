# Agent Note: revealing a file selects it

Status: implemented

English | [中文](2026-12-02-revealing-a-file-selects-it.zh.md)

Partially supersedes the "folder, not file" half of
[images arrive on their own, and a landed file can be shown in its folder](../feature/2026-10-09-images-arrive-on-their-own-and-a-file-can-be-shown-in-its-folder.md)
and the `/select,` rejection recorded in
[a folder spelled with the wrong slash opened Documents](../bug-fix/2026-10-10-a-folder-spelled-with-the-wrong-slash-opened-documents.md).
Everything else those notes decided — the context menu, the `localPath`
contract, the slash conversion, the Android channel — is unchanged and still
current.

## Problem

打开所在目录 answered "where is it" by opening the folder and leaving the
user to find the file themselves — in a folder that may hold many files with
similar names, right after a transfer whose whole point was that one
particular file just arrived. The path was already in hand
(`TransferView.localPath`); only the shell argument was not using it.

## Decision

On Windows the revealer now asks Explorer for the file itself:
`Process.run('explorer', [explorerSelectArgument(path)])`, where
`explorerSelectArgument` is `/select,` plus `explorerArgument(path)` — the
same slash conversion, applied to the path *before* the prefix is added, so
the switch's own `/` is never converted into `\select,`.

The earlier rejection of `/select,` rested on a quoting worry that does not
survive inspection: the switch and its argument are a **single** token
(`/select,C:\a b\c.png`), so a launcher that quotes an argument containing a
space wraps the pair whole, and `CommandLineToArgvW` hands Explorer the pair
intact. There are not two arguments for quoting to pull apart — the failure
mode the note described cannot occur through `Process.run`, which never goes
near `cmd`.

`folderOf` keeps its job, reduced to what is still true: it refuses a bare
file name (whose "folder" is the process's working directory) before either
platform is asked, and on Android its answer is still the only thing a file
manager can be handed.

Android is unchanged: `openFolder` sends `ACTION_VIEW` on a `resource/folder`
`content://` URI, and no standard intent lets a file manager select one file
inside a directory. The menu item keeps promising the folder there, which is
what it still delivers.

## Alternatives considered

**Keep opening the folder only.** Rejected by the request itself: the folder
was already the answer, and the complaint was that it was not answer enough.

**Select on Android too, via a file-manager-specific extra.** Rejected:
there is no standard extra for "open this directory with that entry
selected"; the few file managers that honour one are not the ones this app
can rely on being installed. A `content://` URI names a file or a folder,
never a selection inside one.

**`Process.start` with `runInShell` or a `cmd /c` wrapper.** Rejected for the
same reason the slash note rejected it for folders: it trades Explorer's
parser for `cmd`'s quoting hazards on a path that is partly peer-influenced
by way of the file name.

**Pass `/select,` and the path as two arguments.** Rejected: Explorer reads
the switch and its argument out of one token; a bare `/select,` is not a
switch it recognises.

## Consequences

- 打开所在目录 on Windows now opens the file's folder with the file itself
  selected — the ordinary answer to "where did that go".
- The tooltip (`openContainingFolder`) still describes the action honestly:
  the folder does open; the selection is a bonus the platform allows.
- `explorerArgument` is unchanged and still guards every Explorer argument,
  including the one inside `/select,` — the prefix is added after conversion,
  never before.
- `test/ui/reveal_test.dart` pins the new argument end to end: a
  `/`-joined received path becomes `/select,` plus a backslash path, a path
  with a space stays inside the one token, and the switch itself is never
  slash-converted.
- Android behaviour, the `Revealer` seam, and every widget-test stand-in are
  untouched: `ScriptedRevealer` still records the path it was asked for.
