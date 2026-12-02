/// Line-based text diff for the developer toolbox.
///
/// The algorithm is the classic dynamic-programming LCS: it is quadratic in
/// the input, which is exactly why [diffLines] refuses inputs over
/// [maxLinesPerSide] rather than hanging the tool on a paste of a whole
/// file. For the sizes a developer actually compares — a config snippet, a
/// log excerpt — it is instant, and being obviously correct matters more
/// than being asymptotically fast.
library;

import 'dart:typed_data';

/// The largest number of lines accepted on either side of a diff.
///
/// 1500 × 1500 cells is the memory ceiling the table is allowed: about
/// 4.5 MB of [Uint16] entries, which is nothing on a desktop and still
/// instant to fill. Past it the tool says "too large" instead of computing.
const int maxLinesPerSide = 1500;

/// What one line of a diff is.
enum DiffKind {
  /// Present in both texts, unchanged.
  same,

  /// Present only in the first ("before") text.
  removed,

  /// Present only in the second ("after") text.
  added,
}

/// One line of a diff result.
class DiffLine {
  const DiffLine(this.kind, this.text);

  /// Whether the line is shared, removed or added.
  final DiffKind kind;

  /// The line's text, without its terminator.
  final String text;
}

/// Thrown when either side exceeds [maxLinesPerSide].
class DiffTooLargeException implements Exception {
  /// Reports which side was too large.
  const DiffTooLargeException(this.side, this.lines);

  /// `before` or `after`.
  final String side;

  /// How many lines that side had.
  final int lines;

  @override
  String toString() =>
      'DiffTooLargeException: $side has $lines lines (max $maxLinesPerSide)';
}

/// Diffs [before] against [after], line by line.
///
/// Lines are split on `\n` with a trailing `\r` stripped, so CRLF files diff
/// the same as LF ones. Throws [DiffTooLargeException] when either side has
/// more than [maxLinesPerSide] lines.
List<DiffLine> diffLines(String before, String after) {
  final a = _split(before);
  final b = _split(after);
  if (a.length > maxLinesPerSide) {
    throw DiffTooLargeException('before', a.length);
  }
  if (b.length > maxLinesPerSide) {
    throw DiffTooLargeException('after', b.length);
  }
  return _lcs(a, b);
}

List<String> _split(String text) {
  if (text.isEmpty) return const [];
  return [
    for (final line in text.split('\n'))
      line.endsWith('\r') ? line.substring(0, line.length - 1) : line,
  ];
}

/// The LCS dynamic program, backtracked into [DiffLine]s.
///
/// `table[i][j]` is the LCS length of `a[i:]` and `b[j:]`, stored flat as
/// `(n + 1) * (m + 1)` [Uint16] entries — the lengths involved never exceed
/// 1500, so 16 bits is exact.
List<DiffLine> _lcs(List<String> a, List<String> b) {
  final n = a.length;
  final m = b.length;
  final width = m + 1;
  final table = Uint16List((n + 1) * width);
  int at(int i, int j) => table[i * width + j];

  for (var i = n - 1; i >= 0; i--) {
    for (var j = m - 1; j >= 0; j--) {
      table[i * width + j] = a[i] == b[j]
          ? at(i + 1, j + 1) + 1
          : _max(at(i + 1, j), at(i, j + 1));
    }
  }

  final result = <DiffLine>[];
  var i = 0;
  var j = 0;
  while (i < n && j < m) {
    if (a[i] == b[j]) {
      result.add(DiffLine(DiffKind.same, a[i]));
      i++;
      j++;
    } else if (at(i + 1, j) >= at(i, j + 1)) {
      result.add(DiffLine(DiffKind.removed, a[i]));
      i++;
    } else {
      result.add(DiffLine(DiffKind.added, b[j]));
      j++;
    }
  }
  while (i < n) {
    result.add(DiffLine(DiffKind.removed, a[i]));
    i++;
  }
  while (j < m) {
    result.add(DiffLine(DiffKind.added, b[j]));
    j++;
  }
  return result;
}

int _max(int a, int b) => a > b ? a : b;
