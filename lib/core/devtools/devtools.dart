/// The pure half of the developer toolbox: every transformation the tools
/// page offers, with no Flutter anywhere near it.
///
/// The split is the same one the rest of the app keeps — `lib/ui` draws and
/// `lib/core` decides — and it is what lets `dart test` cover these functions
/// on a machine that cannot pump a widget. A codec that threw inside a build
/// method would be a bug a widget test could only catch by rendering it.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

// ------------------------------------------------------------------ Base64

/// UTF-8 text to standard Base64, the alphabet with padding.
String base64EncodeText(String text) => base64Encode(utf8.encode(text));

/// Base64 back to UTF-8 text.
///
/// Whitespace inside the input is ignored first — pasted Base64 routinely
/// arrives wrapped at 64 or 76 columns, and `base64Decode` rejects it.
///
/// Throws [FormatException] on input that is not Base64, and on Base64 that
/// does not decode to valid UTF-8 — the second failure matters because
/// arbitrary bytes are legal Base64 but not always legal text.
String base64DecodeText(String encoded) {
  final compact = encoded.replaceAll(RegExp(r'\s+'), '');
  final bytes = base64Decode(compact);
  return utf8.decode(bytes, allowMalformed: false);
}

// ------------------------------------------------------------------ URL

/// Percent-encodes [text] for use as a single URL component.
///
/// Component-wise rather than whole-URL encoding: a developer pasting
/// `a=b&c=d` into a query value wants the `&` escaped, which is what
/// [Uri.encodeComponent] does and `Uri.encodeFull` does not.
String urlEncodeComponent(String text) => Uri.encodeComponent(text);

/// The inverse of [urlEncodeComponent].
///
/// Throws [ArgumentError] on a malformed escape such as a lone `%`.
String urlDecodeComponent(String encoded) => Uri.decodeComponent(encoded);

// ------------------------------------------------------------------ JSON

/// Deepest object/array nesting accepted, checked *before* decoding.
///
/// `jsonDecode`, `JsonEncoder` and even a hand-rolled minifier all recurse
/// per level, and a few thousand nested brackets are enough input to
/// overflow the isolate's stack — a crash, not a [FormatException]. The
/// scan is a single pass that skips string contents, so brackets inside a
/// string cannot confuse it.
const int jsonMaxDepth = 512;

/// A [FormatException] for input that *is* the format but is beyond what the
/// tool will process — nesting past the depth cap, a number the format
/// cannot carry exactly.
///
/// Kept distinct from a syntax [FormatException] because the UI must not
/// call `{"a":` + 600 nested arrays "not JSON": it parses fine, it is just
/// deeper than a recursive printer survives. The catch sites tell the two
/// apart by type, not by matching message text.
class DevtoolsTooComplexException extends FormatException {
  /// Creates the exception with [message].
  DevtoolsTooComplexException(super.message);
}

/// Re-serializes [input] as indented JSON.
///
/// Throws [FormatException] when [input] is not JSON — including input that
/// is too deeply nested or carries a number JSON cannot represent exactly,
/// both of which would otherwise escape as a stack overflow or a
/// `JsonUnsupportedObjectError` the caller never sees.
String jsonFormat(String input) {
  _checkJson(input, checkNumbers: true);
  try {
    final decoded = jsonDecode(input);
    return const JsonEncoder.withIndent('  ').convert(decoded);
  } on FormatException {
    rethrow;
  } on Object catch (e) {
    throw FormatException('Cannot format JSON: $e');
  }
}

/// The minified form of [input]: insignificant whitespace removed, every
/// literal — numbers included — carried through verbatim.
///
/// Minifying does not decode and re-encode, because that round trip is
/// lossy: `jsonDecode` reads `9223372036854775808` as a double and
/// `jsonEncode` writes back `9223372036854776000.0`, silently changing the
/// document. Stripping whitespace keeps every byte of every literal, so a
/// minifier is honest about a document it cannot fully represent.
///
/// Throws [FormatException] on non-JSON, same as [jsonFormat].
String jsonMinify(String input) {
  _checkJson(input, checkNumbers: false);
  // Validation only — the decoded tree is discarded on purpose, so a
  // literal the decoder cannot represent exactly (1e999, a huge integer)
  // still minifies: the output keeps the bytes it was given.
  jsonDecode(input);
  return _stripJsonWhitespace(input);
}

/// One pass over [input]: bounds nesting at [jsonMaxDepth] and, when
/// [checkNumbers] is set, refuses numeric literals that would not survive a
/// decode/encode round trip — integers beyond int64 and doubles that are
/// non-finite or underflow to zero.
void _checkJson(String input, {required bool checkNumbers}) {
  var depth = 0;
  var inString = false;
  var escaped = false;
  var i = 0;
  while (i < input.length) {
    final c = input.codeUnitAt(i);
    if (inString) {
      if (escaped) {
        escaped = false;
      } else if (c == 0x5C) {
        escaped = true;
      } else if (c == 0x22) {
        inString = false;
      }
      i++;
      continue;
    }
    if (c == 0x22) {
      inString = true;
      i++;
      continue;
    }
    if (c == 0x7B || c == 0x5B) {
      // '{' or '['
      depth++;
      if (depth > jsonMaxDepth) {
        throw DevtoolsTooComplexException('JSON nested too deeply');
      }
    } else if (c == 0x7D || c == 0x5D) {
      depth--;
    } else if (checkNumbers && (c == 0x2D || (c >= 0x30 && c <= 0x39))) {
      var j = i + 1;
      while (j < input.length && _isJsonNumberChar(input.codeUnitAt(j))) {
        j++;
      }
      _checkJsonNumber(input.substring(i, j));
      i = j;
      continue;
    }
    i++;
  }
}

bool _isJsonNumberChar(int c) =>
    (c >= 0x30 && c <= 0x39) ||
    c == 0x2B || // +
    c == 0x2D || // -
    c == 0x2E || // .
    c == 0x45 || // E
    c == 0x65; // e

void _checkJsonNumber(String token) {
  if (RegExp(r'^-?\d+$').hasMatch(token)) {
    // An integer literal that does not fit int64 decodes to a double and
    // re-encodes with different digits — refuse rather than corrupt.
    if (int.tryParse(token) == null) {
      throw DevtoolsTooComplexException('JSON integer out of range');
    }
    return;
  }
  final value = double.tryParse(token);
  if (value == null || value.isInfinite || value.isNaN) {
    throw DevtoolsTooComplexException('JSON number out of range');
  }
  if (value == 0 && RegExp(r'[1-9]').hasMatch(token)) {
    // Underflow: `1e-999` is a nonzero literal that decodes to 0.0.
    throw DevtoolsTooComplexException('JSON number out of range');
  }
}

/// Removes JSON's four insignificant whitespace characters outside string
/// literals. Everything else — including the inside of strings — is copied
/// byte for byte.
String _stripJsonWhitespace(String input) {
  final out = StringBuffer();
  var inString = false;
  var escaped = false;
  for (var i = 0; i < input.length; i++) {
    final c = input.codeUnitAt(i);
    if (inString) {
      out.writeCharCode(c);
      if (escaped) {
        escaped = false;
      } else if (c == 0x5C) {
        escaped = true;
      } else if (c == 0x22) {
        inString = false;
      }
      continue;
    }
    if (c == 0x22) {
      inString = true;
      out.writeCharCode(c);
    } else if (c != 0x20 && c != 0x09 && c != 0x0A && c != 0x0D) {
      out.writeCharCode(c);
    }
  }
  return out.toString();
}

// ------------------------------------------------------------------ Hash

/// Every digest the hash tool offers, keyed by the algorithm's display name.
///
/// The names are the ones a developer types into a search — `MD5`, `SHA-1` —
/// so they are fixed strings here rather than localized: a hash algorithm is
/// not a word that translates. A map rather than a list because the UI asks
/// for them by name, and insertion order is the display order.
final Map<String, Hash> hashAlgorithms = {
  'MD5': md5,
  'SHA-1': sha1,
  'SHA-256': sha256,
  'SHA-512': sha512,
};

/// The lowercase hex digest of UTF-8 [text] under [algorithm].
String hashText(String algorithm, String text) {
  final hash = hashAlgorithms[algorithm];
  if (hash == null) {
    throw ArgumentError.value(algorithm, 'algorithm', 'Unknown hash');
  }
  return hash.convert(utf8.encode(text)).toString();
}

/// Every offered digest of [text], in [hashAlgorithms] order.
Map<String, String> hashAll(String text) => {
  for (final entry in hashAlgorithms.entries)
    entry.key: entry.value.convert(utf8.encode(text)).toString(),
};

// ------------------------------------------------------------------ UUID

final Random _secureRandom = Random.secure();

/// A random RFC 4122 version-4 UUID, formatted
/// `xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx`.
///
/// [Random.secure] rather than [Random]: a UUID used as an idempotency key
/// or a temp name must not be guessable from the seed.
String uuidV4() {
  final bytes = Uint8List(16);
  for (var i = 0; i < bytes.length; i++) {
    bytes[i] = _secureRandom.nextInt(256);
  }
  // Version 4 in the high nibble of byte 6, and the RFC 4122 variant
  // (10xx) in the top two bits of byte 8 — without these the string looks
  // like a UUID but is not one to anything that validates it.
  bytes[6] = (bytes[6] & 0x0F) | 0x40;
  bytes[8] = (bytes[8] & 0x3F) | 0x80;
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
      '${hex.substring(20)}';
}

// ------------------------------------------------------------------ Time

/// The different renderings of one instant the timestamp tool shows.
class TimestampConversion {
  const TimestampConversion(this.moment);

  /// The instant, in UTC.
  final DateTime moment;

  /// Seconds since the Unix epoch, rounded down — `-0.5` is `-1`, the same
  /// floor convention `DateTime` itself uses for pre-epoch instants.
  int get unixSeconds => (moment.millisecondsSinceEpoch / 1000).floor();

  /// Milliseconds since the Unix epoch.
  int get unixMillis => moment.millisecondsSinceEpoch;

  /// ISO 8601 in UTC, e.g. `2026-12-01T02:30:00.000Z`.
  String get isoUtc => moment.toUtc().toIso8601String();

  /// ISO 8601 in the device's local zone, e.g. `2026-12-01T10:30:00.000+08:00`.
  String get isoLocal => moment.toLocal().toIso8601String();
}

/// Reads [input] as a timestamp and returns the instant it names, or null
/// when it is neither a Unix timestamp nor an ISO 8601 date-time.
///
/// All digits mean Unix time, and the unit is decided by magnitude — the
/// convention every online converter documents: below 10^10 is seconds
/// (ten digits covers up to the year 2286), below 10^14 is milliseconds,
/// anything larger is divided down by 1000 until it is. Magnitude rather
/// than digit count so that leading zeros cannot change the answer. The
/// seconds bound sits at 10^10 rather than 10^11 on purpose: an eleven-digit
/// value read as seconds lands in the year 5138, which no real timestamp
/// means, while read as milliseconds it is a plausible 1973. Anything else goes to [DateTime.tryParse].
/// Null covers both "not a timestamp" and "out of range", because to the
/// user typing `2026-` both mean the same thing: keep typing.
DateTime? parseTimestamp(String input) {
  final trimmed = input.trim();
  if (trimmed.isEmpty) return null;
  if (RegExp(r'^-?\d+$').hasMatch(trimmed)) {
    final parsed = int.tryParse(trimmed);
    if (parsed == null) return null;
    final magnitude = parsed.abs();
    int millis;
    if (magnitude < 10000000000) {
      millis = parsed * 1000;
    } else if (magnitude < 100000000000000) {
      millis = parsed;
    } else {
      // Microseconds or finer: divide until the value fits milliseconds,
      // which is any magnitude below 10^14.
      var value = parsed;
      while (value.abs() >= 100000000000000) {
        // Floor division, not `~/`: for a negative pre-epoch value `~/`
        // truncates toward zero and would report a second late.
        value = value < 0 ? -((-value + 999) ~/ 1000) : value ~/ 1000;
      }
      millis = value;
    }
    try {
      return DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true);
    } on Object {
      return null;
    }
  }
  final parsed = DateTime.tryParse(trimmed);
  return parsed?.toUtc();
}

// ------------------------------------------------------------------ Color

/// An RGB colour, each channel 0–255.
class RgbColor {
  const RgbColor(this.r, this.g, this.b);

  final int r;
  final int g;
  final int b;

  @override
  bool operator ==(Object other) =>
      other is RgbColor && other.r == r && other.g == g && other.b == b;

  @override
  int get hashCode => Object.hash(r, g, b);
}

/// Parses [input] as `#rgb`, `#rrggbb`, `rgb(r, g, b)`, `rgba(r, g, b, a)`
/// or `hsl(h, s%, l%)`.
///
/// Returns null rather than throwing: the tool shows the input's own hint
/// until it parses, and a half-typed `#ff` is on its way to being a colour.
/// An `rgba()` alpha below 1 also returns null — [RgbColor] has no alpha
/// channel, and silently dropping it would report a different colour than
/// the one typed.
RgbColor? parseColor(String input) {
  final text = input.trim();
  final hex = RegExp(r'^#?([0-9a-fA-F]{3}|[0-9a-fA-F]{6})$').firstMatch(text);
  if (hex != null) {
    var digits = hex.group(1)!;
    if (digits.length == 3) {
      digits = digits.split('').map((c) => '$c$c').join();
    }
    final value = int.parse(digits, radix: 16);
    return RgbColor((value >> 16) & 0xFF, (value >> 8) & 0xFF, value & 0xFF);
  }
  final rgba = RegExp(
    r'^rgba?\(\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})\s*(?:,\s*([\d.]+)\s*)?\)$',
  ).firstMatch(text);
  if (rgba != null) {
    if (!_alphaAcceptable(rgba.group(4))) return null;
    final channels = [for (var i = 1; i <= 3; i++) int.parse(rgba.group(i)!)];
    if (channels.any((c) => c > 255)) return null;
    return RgbColor(channels[0], channels[1], channels[2]);
  }
  final hsl = RegExp(
    r'^hsla?\(\s*(-?[\d.]+)(?:deg)?\s*,\s*([\d.]+)%\s*,\s*([\d.]+)%(?:\s*,\s*([\d.]+)\s*)?\)$',
    caseSensitive: false,
  ).firstMatch(text);
  if (hsl != null) {
    if (!_alphaAcceptable(hsl.group(4))) return null;
    final h = double.tryParse(hsl.group(1)!);
    final s = double.tryParse(hsl.group(2)!);
    final l = double.tryParse(hsl.group(3)!);
    if (h == null || s == null || l == null) return null;
    return _hslToRgb(h, s, l);
  }
  return null;
}

/// Whether an alpha channel can be honoured: absent, or exactly 1. Anything
/// else — including an unparseable one — is refused rather than dropped.
bool _alphaAcceptable(String? alpha) {
  if (alpha == null) return true;
  final value = double.tryParse(alpha);
  return value != null && value >= 1;
}

/// HSL → RGB, the inverse of [colorToHsl]. Saturation and lightness are
/// percentages; hue wraps, so `hsl(480, …)` is `hsl(120, …)`.
RgbColor _hslToRgb(double h, double s, double l) {
  final hue = ((h % 360) + 360) % 360 / 60;
  final sat = s.clamp(0, 100) / 100;
  final light = l.clamp(0, 100) / 100;
  final c = (1 - (2 * light - 1).abs()) * sat;
  final x = c * (1 - (hue % 2 - 1).abs());
  final m = light - c / 2;
  final (r, g, b) = switch (hue.floor()) {
    0 => (c, x, 0.0),
    1 => (x, c, 0.0),
    2 => (0.0, c, x),
    3 => (0.0, x, c),
    4 => (x, 0.0, c),
    _ => (c, 0.0, x),
  };
  int channel(double v) => ((v + m) * 255).round().clamp(0, 255);
  return RgbColor(channel(r), channel(g), channel(b));
}

/// `#rrggbb`, lowercase — the form design tools and CSS both accept.
String colorToHex(RgbColor color) =>
    '#${color.r.toRadixString(16).padLeft(2, '0')}'
    '${color.g.toRadixString(16).padLeft(2, '0')}'
    '${color.b.toRadixString(16).padLeft(2, '0')}';

/// `rgb(r, g, b)` with decimal channels.
String colorToRgb(RgbColor color) => 'rgb(${color.r}, ${color.g}, ${color.b})';

/// `hsl(h, s%, l%)` with h in degrees and s/l as percentages.
///
/// The standard RGB→HSL conversion; hue is rounded to a whole degree and
/// saturation/lightness to one decimal, which is as precise as the format
/// is ever written.
String colorToHsl(RgbColor color) {
  final r = color.r / 255;
  final g = color.g / 255;
  final b = color.b / 255;
  final hi = [r, g, b].reduce(max);
  final lo = [r, g, b].reduce(min);
  final l = (hi + lo) / 2;
  if (hi == lo) return 'hsl(0, 0.0%, ${_pct(l)}%)';
  final d = hi - lo;
  final s = l > 0.5 ? d / (2 - hi - lo) : d / (hi + lo);
  double h;
  if (hi == r) {
    h = (g - b) / d + (g < b ? 6 : 0);
  } else if (hi == g) {
    h = (b - r) / d + 2;
  } else {
    h = (r - g) / d + 4;
  }
  h *= 60;
  return 'hsl(${h.round()}, ${_pct(s)}%, ${_pct(l)}%)';
}

String _pct(double value) => (value * 100).toStringAsFixed(1);

// ------------------------------------------------------------------ Text stats

/// What [analyzeText] counted.
class TextStats {
  const TextStats({
    required this.characters,
    required this.charactersNoWhitespace,
    required this.words,
    required this.lines,
    required this.bytes,
  });

  /// UTF-16 code units — what a Flutter [TextField] holds.
  final int characters;

  /// Code units that are not whitespace.
  final int charactersNoWhitespace;

  /// Whitespace-separated runs — the count a "word count" means in English.
  /// For Chinese text every character is its own run boundary only when
  /// spaced, so this is the honest number rather than a CJK-aware guess.
  final int words;

  /// Lines, with a trailing newline not counting as an extra empty line.
  final int lines;

  /// UTF-8 bytes — what the text costs on the wire or on disk.
  final int bytes;
}

/// Counts the things a developer asks a text about.
TextStats analyzeText(String text) {
  final trimmed = text.trimRight();
  return TextStats(
    characters: text.length,
    charactersNoWhitespace: text.replaceAll(RegExp(r'\s'), '').length,
    words: text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length,
    lines: trimmed.isEmpty ? 0 : '\n'.allMatches(trimmed).length + 1,
    bytes: utf8.encode(text).length,
  );
}

// ------------------------------------------------------------------ Password

const String passwordUppercase = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
const String passwordLowercase = 'abcdefghijklmnopqrstuvwxyz';
const String passwordDigits = '0123456789';
const String passwordSymbols = '!@#%^&*()-_=+[]{};:,.<>?/~';

/// Generates a password of [length] characters from the character sets the
/// caller enabled.
///
/// At least one character is guaranteed from each enabled set — a password
/// that happens to contain no digit is technically valid and practically
/// useless, and the guarantee costs one shuffle. Throws [ArgumentError] when
/// nothing is enabled or [length] is below the number of enabled sets.
String generatePassword({
  int length = 16,
  bool upper = true,
  bool lower = true,
  bool digits = true,
  bool symbols = false,
}) {
  final sets = [
    if (upper) passwordUppercase,
    if (lower) passwordLowercase,
    if (digits) passwordDigits,
    if (symbols) passwordSymbols,
  ];
  if (sets.isEmpty) {
    throw ArgumentError('At least one character set is required');
  }
  if (length < sets.length) {
    throw ArgumentError('Length must be at least the number of sets');
  }
  final all = sets.join();
  final chars = <int>[
    // One guaranteed character per enabled set.
    for (final set in sets) set.codeUnitAt(_secureRandom.nextInt(set.length)),
  ];
  while (chars.length < length) {
    chars.add(all.codeUnitAt(_secureRandom.nextInt(all.length)));
  }
  // Fisher–Yates so the guaranteed characters are not always the prefix.
  for (var i = chars.length - 1; i > 0; i--) {
    final j = _secureRandom.nextInt(i + 1);
    final tmp = chars[i];
    chars[i] = chars[j];
    chars[j] = tmp;
  }
  return String.fromCharCodes(chars);
}

// ------------------------------------------------------------------ Regex

/// One match of a regular expression, with its capture groups.
class RegexMatch {
  const RegexMatch(this.text, this.groups);

  /// The whole match.
  final String text;

  /// Capture groups 1…n; a group that did not participate is null.
  final List<String?> groups;
}

/// All matches of [pattern] in [text].
///
/// Throws whatever [RegExp] throws on a malformed pattern — the tool shows
/// that message verbatim, because "missing closing parenthesis" is more use
/// to a developer than a generic "invalid".
///
/// Synchronous and unbounded: fine for tests and small inputs, but a
/// catastrophic-backtracking pattern or a huge match count will stall or
/// flood the caller. UI code should use [regexScan] instead.
List<RegexMatch> regexMatches(
  String pattern,
  String text, {
  bool caseSensitive = true,
  bool multiLine = false,
  bool dotAll = false,
  bool unicode = false,
}) {
  final regex = RegExp(
    pattern,
    caseSensitive: caseSensitive,
    multiLine: multiLine,
    dotAll: dotAll,
    unicode: unicode,
  );
  return [
    for (final match in regex.allMatches(text))
      RegexMatch(match.group(0)!, [
        for (var i = 1; i <= match.groupCount; i++) match.group(i),
      ]),
  ];
}

/// The outcome of a [regexScan]: how many matches exist and the first
/// [maxKeep] of them.
class RegexScan {
  const RegexScan({
    required this.total,
    required this.matches,
    required this.truncated,
  });

  /// Every match the pattern has in the text, including ones past the cap.
  final int total;

  /// At most [regexScan]'s `maxKeep` matches, in order.
  final List<RegexMatch> matches;

  /// Whether [total] exceeds [matches]' length.
  final bool truncated;
}

/// How many matches [regexScan] keeps by default. Enough to fill the screen
/// several times over; the total count still reports the real number.
const int regexScanMaxKeep = 500;

/// How many scans may run at once. Each scan is a full isolate, and the
/// per-scan [timeout] lives on the *main* isolate — past a handful of
/// concurrent scans the timers that enforce those timeouts stop firing and
/// the whole app freezes behind work nobody bounded. Half the cores leaves
/// the UI thread and the rest of the app room to breathe.
int get _regexScanSlots => max(1, Platform.numberOfProcessors ~/ 2);

int _activeRegexScans = 0;
final List<Completer<void>> _regexScanWaiters = [];

/// Takes a scan slot, queueing behind running scans when they are all busy.
///
/// The wait is bounded by [timeout]: a scan that cannot start in time fails
/// as [TimeoutException] rather than spawning late, because by then its
/// answer would be stale anyway. Queue time counts against the same budget
/// the run itself gets — the caller sees one deadline, not two.
Future<void> _acquireRegexScanSlot(Duration timeout) async {
  if (_activeRegexScans < _regexScanSlots) {
    _activeRegexScans++;
    return;
  }
  final completer = Completer<void>();
  _regexScanWaiters.add(completer);
  try {
    await completer.future.timeout(
      timeout,
      onTimeout: () => throw TimeoutException('regex scan queue'),
    );
    _activeRegexScans++;
  } on Object {
    _regexScanWaiters.remove(completer);
    rethrow;
  }
}

void _releaseRegexScanSlot() {
  _activeRegexScans--;
  if (_regexScanWaiters.isNotEmpty) {
    _regexScanWaiters.removeAt(0).complete();
  }
}

/// Runs [regexMatches]-style matching on a separate isolate, kills it when
/// [timeout] elapses, and caps the kept matches at [maxKeep].
///
/// A regular expression is the one tool input that can make the engine work
/// arbitrarily hard — `(a+)+$` on thirty-one characters is seconds of pure
/// CPU — and `RegExp` offers no way to interrupt a running match. The only
/// honest bound is another isolate: the scan runs there, the caller waits
/// with a deadline, and [Isolate.kill] is what actually stops the work.
/// `Isolate.run(...).timeout(...)` would *not* do — the timeout abandons the
/// result but the isolate keeps burning CPU behind it.
///
/// Concurrency is bounded by [_regexScanSlots]: a scan past the cap waits in
/// a queue whose wait counts against [timeout], so a burst of inputs cannot
/// pile up isolates faster than they drain.
///
/// Throws [FormatException] for a malformed pattern (the worker reports the
/// `RegExp` error verbatim) and [TimeoutException] when the scan — queue
/// wait included — outlives [timeout].
Future<RegexScan> regexScan(
  String pattern,
  String text, {
  bool caseSensitive = true,
  bool multiLine = false,
  bool dotAll = false,
  bool unicode = false,
  Duration timeout = const Duration(seconds: 5),
  int maxKeep = regexScanMaxKeep,
}) async {
  // One deadline for the whole call: the queue wait, the isolate spawn and
  // the scan itself all draw from the same [timeout] budget. Two sequential
  // `timeout` calls would silently double it.
  final deadline = Stopwatch()..start();
  await _acquireRegexScanSlot(timeout);
  try {
    final port = ReceivePort();
    final isolate = await Isolate.spawn(_regexScanWorker, [
      pattern,
      text,
      caseSensitive,
      multiLine,
      dotAll,
      unicode,
      maxKeep,
      port.sendPort,
    ]);
    try {
      final remaining = timeout - deadline.elapsed;
      if (remaining <= Duration.zero) {
        throw TimeoutException('regex scan', timeout);
      }
      final reply = await port.first.timeout(remaining);
      final fields = reply as List<Object?>;
      if (fields[0] == 'error') {
        throw FormatException(fields[1] as String);
      }
      final kept = (fields[2] as List).cast<List<String?>>();
      final matches = [
        for (final entry in kept) RegexMatch(entry[0]!, entry.sublist(1)),
      ];
      final total = fields[1] as int;
      return RegexScan(
        total: total,
        matches: matches,
        truncated: total > matches.length,
      );
    } finally {
      // Whether the scan finished, failed or timed out, the isolate's work
      // is done or unwanted — killing an already-dead isolate is a no-op.
      isolate.kill(priority: Isolate.immediate);
      port.close();
    }
  } finally {
    _releaseRegexScanSlot();
  }
}

/// The isolate entry point for [regexScan].
///
/// Everything arrives and leaves as sendable values — strings, numbers,
/// booleans, ports and lists thereof — because a [RegexMatch] instance
/// cannot cross an isolate boundary. The reply is `[status, …]`: `ok` carries
/// the total count and the kept matches (each a flat list whose first element
/// is the whole match and the rest its groups), `error` carries the message.
void _regexScanWorker(List<Object?> job) {
  final port = job[7] as SendPort;
  final pattern = job[0] as String;
  final text = job[1] as String;
  final caseSensitive = job[2] as bool;
  final multiLine = job[3] as bool;
  final dotAll = job[4] as bool;
  final unicode = job[5] as bool;
  final maxKeep = job[6] as int;
  try {
    final regex = RegExp(
      pattern,
      caseSensitive: caseSensitive,
      multiLine: multiLine,
      dotAll: dotAll,
      unicode: unicode,
    );
    var total = 0;
    final kept = <List<String?>>[];
    for (final match in regex.allMatches(text)) {
      total++;
      if (kept.length < maxKeep) {
        kept.add([
          match.group(0)!,
          for (var i = 1; i <= match.groupCount; i++) match.group(i),
        ]);
      }
    }
    port.send(['ok', total, kept]);
  } on Object catch (e) {
    port.send(['error', e.toString()]);
  }
}
