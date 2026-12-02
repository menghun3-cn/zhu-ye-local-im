/// Cron expression parsing and next-run computation for the developer
/// toolbox.
///
/// The dialect is standard five-field cron — minute, hour, day-of-month,
/// month, day-of-week — with `*`, lists, ranges, steps and the JAN–DEC /
/// SUN–SAT names. The day rule follows cron's own quirk: when both
/// day-of-month and day-of-week are restricted a day matches when *either*
/// does, which is why the two fields are kept apart all the way to the
/// matcher instead of being merged into one set of days.
library;

import 'dart:math' as math;

/// A parsed cron expression, ready to answer "when does it next run".
class CronSchedule {
  CronSchedule._({
    required this.minutes,
    required this.hours,
    required this.months,
    required this.daysOfMonth,
    required this.daysOfWeek,
    required this.domRestricted,
    required this.dowRestricted,
  });

  /// Parses [expression]. Throws [FormatException] on anything that is not
  /// five valid fields — the message names the field, because "bad cron"
  /// without the field is a riddle.
  factory CronSchedule.parse(String expression) {
    final fields = expression.trim().split(RegExp(r'\s+'));
    if (fields.length != 5) {
      throw const FormatException('Expected five fields');
    }
    final daysOfMonth = _parseField(fields[2], 1, 31, const {}, 'day-of-month');
    final daysOfWeek = _parseField(fields[4], 0, 7, const {
      'SUN': 0,
      'MON': 1,
      'TUE': 2,
      'WED': 3,
      'THU': 4,
      'FRI': 5,
      'SAT': 6,
    }, 'day-of-week');
    return CronSchedule._(
      minutes: _parseField(fields[0], 0, 59, const {}, 'minute'),
      hours: _parseField(fields[1], 0, 23, const {}, 'hour'),
      daysOfMonth: daysOfMonth,
      months: _parseField(fields[3], 1, 12, const {
        'JAN': 1,
        'FEB': 2,
        'MAR': 3,
        'APR': 4,
        'MAY': 5,
        'JUN': 6,
        'JUL': 7,
        'AUG': 8,
        'SEP': 9,
        'OCT': 10,
        'NOV': 11,
        'DEC': 12,
      }, 'month'),
      daysOfWeek: daysOfWeek,
      // "Restricted" is semantic, not textual: `*/1` parses to every value
      // and must behave like `*`, or `0 0 */1 * MON` would fire daily
      // under the either-match rule instead of on Mondays only. A field
      // whose set covers its whole domain restricts nothing.
      domRestricted: !_coversWholeDomain(daysOfMonth, 1, 31),
      dowRestricted: !_coversWholeDomain(daysOfWeek, 0, 6),
    );
  }

  /// The allowed values of each field, as sorted sets.
  final Set<int> minutes;
  final Set<int> hours;
  final Set<int> months;
  final Set<int> daysOfMonth;
  final Set<int> daysOfWeek;

  /// Whether each day field actually restricts the day set — semantic,
  /// not textual: `*/1` covers every day and counts as unrestricted, the
  /// input to cron's either-match rule.
  final bool domRestricted;
  final bool dowRestricted;

  /// The next [count] run times strictly after [after], in [after]'s own
  /// timezone (UTC stays UTC, local stays local).
  ///
  /// The search jumps field-by-field rather than minute-by-minute, so even
  /// `0 0 29 2 *` — which only fires on leap years — answers in
  /// milliseconds. Two bounds keep a schedule that can never fire from
  /// hanging the tool: [guard] caps raw iterations, and the horizon caps
  /// how far ahead is worth looking. The horizon is derived from [count]:
  /// the longest legitimate gap between two runs is eight years (the
  /// 2096→2104 leap-year skip), so `count` runs can be `count × 8` years
  /// out — a fixed ten-year window silently truncated a five-run request
  /// for a leap-day schedule. [searchHorizonYears] is the floor, not the
  /// whole story; `0 0 31 2 *` (February 31st) still finds nothing.
  List<DateTime> nextRuns(DateTime after, {int count = 5}) {
    final runs = <DateTime>[];
    var candidate = _floorToMinute(after).add(const Duration(minutes: 1));
    final horizonYears = math.max(searchHorizonYears, count * 8);
    final maxYear = after.year + horizonYears;
    var guard = 0;
    while (runs.length < count && guard++ < 200000) {
      if (candidate.year > maxYear) break;
      final advanced = _advance(candidate);
      if (advanced == null) break;
      candidate = advanced;
      if (_matches(candidate)) {
        runs.add(candidate);
        candidate = candidate.add(const Duration(minutes: 1));
      }
    }
    return runs;
  }

  /// The smallest horizon [nextRuns] searches, in years — the floor under
  /// the `count`-derived window described on the method. See its doc.
  static const int searchHorizonYears = 10;

  /// Whether [candidate] satisfies every field.
  bool _matches(DateTime candidate) {
    if (!months.contains(candidate.month)) return false;
    if (domRestricted && dowRestricted) {
      // Cron's quirk: two restricted day fields match on either.
      final domOk = daysOfMonth.contains(candidate.day);
      final dowOk = daysOfWeek.contains(candidate.weekday % 7);
      if (!domOk && !dowOk) return false;
    } else if (domRestricted) {
      if (!daysOfMonth.contains(candidate.day)) return false;
    } else if (dowRestricted) {
      if (!daysOfWeek.contains(candidate.weekday % 7)) return false;
    }
    return hours.contains(candidate.hour) && minutes.contains(candidate.minute);
  }

  /// Jumps [candidate] forward to the next minute that could still match,
  /// or null when no such minute exists within a sane horizon. Returns the
  /// same instant when nothing needed skipping — the caller checks
  /// [_matches] on it.
  DateTime? _advance(DateTime candidate) {
    // Month first: the coarsest field decides everything below it.
    if (!months.contains(candidate.month)) {
      return _firstOfNextMonth(candidate);
    }
    if (!_dayMatches(candidate)) {
      return _nextDay(candidate);
    }
    if (!hours.contains(candidate.hour)) {
      final nextHour = _nextAllowed(hours, candidate.hour);
      if (nextHour != null) {
        return _at(candidate, hour: nextHour, minute: _first(minutes));
      }
      return _nextDay(candidate);
    }
    if (!minutes.contains(candidate.minute)) {
      final nextMinute = _nextAllowed(minutes, candidate.minute);
      if (nextMinute != null) {
        return _at(candidate, minute: nextMinute);
      }
      // No later minute this hour: try the next allowed hour today, else
      // tomorrow.
      final nextHour = _nextAllowed(hours, candidate.hour);
      if (nextHour != null) {
        return _at(candidate, hour: nextHour, minute: _first(minutes));
      }
      return _nextDay(candidate);
    }
    return candidate;
  }

  bool _dayMatches(DateTime candidate) {
    if (domRestricted && dowRestricted) {
      return daysOfMonth.contains(candidate.day) ||
          daysOfWeek.contains(candidate.weekday % 7);
    }
    if (domRestricted) return daysOfMonth.contains(candidate.day);
    if (dowRestricted) return daysOfWeek.contains(candidate.weekday % 7);
    return true;
  }

  /// The first day of the next allowed month, at 00:00.
  DateTime _firstOfNextMonth(DateTime candidate) {
    var year = candidate.year;
    var month = candidate.month;
    // Walk months forward until an allowed one appears; at most 12 steps
    // because every field has at least one allowed value.
    for (var i = 0; i < 24; i++) {
      month++;
      if (month > 12) {
        month = 1;
        year++;
      }
      if (months.contains(month)) {
        return _make(
          year,
          month,
          1,
          _first(hours),
          _first(minutes),
          candidate.isUtc,
        );
      }
    }
    return candidate;
  }

  /// The next day at 00:00. DateTime normalises `day + 1` into the next
  /// month itself, including across a year boundary.
  DateTime _nextDay(DateTime candidate) {
    final next = candidate.isUtc
        ? DateTime.utc(candidate.year, candidate.month, candidate.day + 1)
        : DateTime(candidate.year, candidate.month, candidate.day + 1);
    return _at(next, hour: _first(hours), minute: _first(minutes));
  }

  /// [candidate] with the given fields replaced; seconds and milliseconds
  /// are always zeroed because cron has no sub-minute resolution.
  DateTime _at(DateTime candidate, {int? hour, int? minute}) {
    return _make(
      candidate.year,
      candidate.month,
      candidate.day,
      hour ?? candidate.hour,
      minute ?? candidate.minute,
      candidate.isUtc,
    );
  }

  DateTime _make(
    int year,
    int month,
    int day,
    int hour,
    int minute,
    bool isUtc,
  ) {
    return isUtc
        ? DateTime.utc(year, month, day, hour, minute)
        : DateTime(year, month, day, hour, minute);
  }

  static DateTime _floorToMinute(DateTime time) => time.isUtc
      ? DateTime.utc(time.year, time.month, time.day, time.hour, time.minute)
      : DateTime(time.year, time.month, time.day, time.hour, time.minute);

  static int _first(Set<int> values) => values.reduce(math.min);

  /// The smallest allowed value strictly greater than [value], or null.
  static int? _nextAllowed(Set<int> values, int value) {
    for (final candidate in values) {
      if (candidate > value) return candidate;
    }
    return null;
  }

  /// Whether [values] contains every value in `[min, max]` — the semantic
  /// definition of "unrestricted" for the either-match day rule. Values
  /// are parser-bounded, so the count alone decides.
  static bool _coversWholeDomain(Set<int> values, int min, int max) =>
      values.length == max - min + 1;

  /// Parses one cron field into its set of allowed values.
  ///
  /// Grammar per comma-separated part: `*`, `*/n`, `a`, `a-b`, `a-b/n`,
  /// `a/n` (meaning `a-max/n`), with names resolved through [names]. The
  /// day-of-week field's `7` folds onto `0` (Sunday) after parsing.
  static Set<int> _parseField(
    String field,
    int min,
    int max,
    Map<String, int> names,
    String label,
  ) {
    final values = <int>{};
    for (final part in field.split(',')) {
      _parsePart(part.trim(), min, max, names, label, values);
    }
    if (values.isEmpty) {
      throw FormatException('Empty $label field', field);
    }
    return values;
  }

  static void _parsePart(
    String part,
    int min,
    int max,
    Map<String, int> names,
    String label,
    Set<int> values,
  ) {
    if (part.isEmpty) {
      throw FormatException('Empty $label term', part);
    }
    final slash = part.indexOf('/');
    final base = slash == -1 ? part : part.substring(0, slash);
    final step = slash == -1 ? 1 : _number(part.substring(slash + 1), label);
    if (step <= 0) {
      throw FormatException('Step must be positive in $label', part);
    }

    int low;
    int high;
    if (base == '*') {
      low = min;
      high = max;
    } else if (base.contains('-')) {
      final bounds = base.split('-');
      if (bounds.length != 2) {
        throw FormatException('Bad range in $label', part);
      }
      low = _value(bounds[0], min, max, names, label);
      high = _value(bounds[1], min, max, names, label);
      if (low > high) {
        throw FormatException('Reversed range in $label', part);
      }
    } else {
      low = _value(base, min, max, names, label);
      // `a/n` means "a through max, every n" in cron dialects that allow
      // it; a bare `a` with no step is just the single value.
      high = slash == -1 ? low : max;
    }
    for (var v = low; v <= high; v += step) {
      values.add(v == 7 && max == 7 ? 0 : v);
    }
  }

  static int _number(String text, String label) {
    final value = int.tryParse(text);
    if (value == null) {
      throw FormatException('Not a number in $label', text);
    }
    return value;
  }

  static int _value(
    String text,
    int min,
    int max,
    Map<String, int> names,
    String label,
  ) {
    final upper = text.toUpperCase();
    final named = names[upper];
    if (named != null) return named;
    final value = _number(text, label);
    if (value < min || value > max) {
      throw FormatException('Out of range in $label', text);
    }
    return value;
  }
}
