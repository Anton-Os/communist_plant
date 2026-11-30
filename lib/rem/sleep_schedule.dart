/// A time of day without a date, e.g. 7:30 or 22:15. Stored as "HH:mm".
class Clock_Time implements Comparable<Clock_Time> {
  const Clock_Time(this.hour, [ this.minute = 0 ])
    : assert(hour >= 0 && hour < 24), assert(minute >= 0 && minute < 60);

  /// From minutes after midnight (wraps around, so 1500 is 01:00).
  factory Clock_Time.fromMinutes(int minutes) {
    final int m = ((minutes % minutesPerDay) + minutesPerDay) % minutesPerDay;
    return Clock_Time(m ~/ 60, m % 60);
  }

  factory Clock_Time.of(DateTime t) => Clock_Time(t.hour, t.minute);

  final int hour;
  final int minute;

  static const int minutesPerDay = 24 * 60;

  /// Minutes after midnight, 0 - 1439.
  int get minutes => hour * 60 + minute;

  /// This time on [day]'s calendar date (local time).
  DateTime on(DateTime day) => DateTime(day.year, day.month, day.day, hour, minute);

  Clock_Time add(Duration d) => Clock_Time.fromMinutes(minutes + d.inMinutes);

  /// "07:30"
  String format() => '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';

  /// "7:30 AM"
  String get label {
    final int h = (hour % 12 == 0) ? 12 : hour % 12;
    return '$h:${minute.toString().padLeft(2, '0')} ${(hour < 12) ? 'AM' : 'PM'}';
  }

  static final RegExp _clock = RegExp(r'^\s*(\d{1,2})(?:\s*[:.h]\s*(\d{2}))?\s*(a\.?m\.?|p\.?m\.?|a|p)?\s*$', caseSensitive: false);

  /// Parses "7", "7:30", "07:30", "19.30", "7pm", "7:30 p.m.", "noon", "midnight". Null when it isn't a time.
  static Clock_Time? tryParse(String? text) {
    if (text == null) return null;
    final String t = text.trim().toLowerCase();
    if (t == 'noon' || t == 'midday') return const Clock_Time(12);
    if (t == 'midnight') return const Clock_Time(0);
    final Match? m = _clock.firstMatch(t);
    if (m == null) return null;
    int hour = int.parse(m.group(1)!);
    final int minute = (m.group(2) != null) ? int.parse(m.group(2)!) : 0;
    final String? meridiem = m.group(3);
    if (minute > 59) return null;
    if (meridiem != null) {
      if (hour < 1 || hour > 12) return null;
      final bool pm = meridiem.startsWith('p');
      if (hour == 12) hour = 0;
      if (pm) hour += 12;
    }
    if (hour > 23) return null;
    return Clock_Time(hour, minute);
  }

  /// Minutes from this time forward to [other] (0 - 1439), wrapping past midnight.
  int minutesUntil(Clock_Time other) => ((other.minutes - minutes) % minutesPerDay + minutesPerDay) % minutesPerDay;

  @override
  int compareTo(Clock_Time other) => minutes.compareTo(other.minutes);

  @override
  bool operator ==(Object other) => other is Clock_Time && other.minutes == minutes;

  @override
  int get hashCode => minutes;

  @override
  String toString() => format();
}

/// Where a person is in their day, according to their [Sleep_Schedule].
enum Rest_Phase {
  asleep,      // between bedtime and wake time
  waking,      // the first [Sleep_Schedule.wakeUpLength] after wake time
  awake,       // the rest of the day
  windingDown, // the last [Sleep_Schedule.windDownLength] before bedtime
}

/// When someone usually gets up and goes to bed, optionally different on weekends.
/// Bedtime may be after midnight (e.g. wake 9:00, bed 01:30).
class Sleep_Schedule {
  const Sleep_Schedule({
    required this.wake,
    required this.bed,
    this.weekendWake,
    this.weekendBed,
    this.windDownLength = const Duration(minutes: 45),
    this.wakeUpLength = const Duration(minutes: 30),
  });

  /// 7:00 to 23:00, used when nothing better is known.
  static const Sleep_Schedule fallback = Sleep_Schedule(wake: Clock_Time(7), bed: Clock_Time(23));

  final Clock_Time wake;
  final Clock_Time bed;
  final Clock_Time? weekendWake;
  final Clock_Time? weekendBed;
  final Duration windDownLength;
  final Duration wakeUpLength;

  static bool _isWeekend(DateTime d) => d.weekday >= DateTime.saturday;

  /// Wake time on [day] (weekend times apply on Saturday and Sunday).
  Clock_Time wakeOn(DateTime day) => (_isWeekend(day)) ? (weekendWake ?? wake) : wake;

  /// Bedtime for the night that starts on [day] (a bedtime after midnight is reached early the next morning).
  /// [weekendBed] applies to nights followed by a weekend day: Friday and Saturday nights.
  Clock_Time bedOn(DateTime day) {
    final DateTime next = DateTime(day.year, day.month, day.day + 1);
    return (_isWeekend(next)) ? (weekendBed ?? bed) : bed;
  }

  /// The awake window (wake → bed) that contains or most recently started before [t].
  ({DateTime wakeAt, DateTime bedAt}) _windowFor(DateTime t) {
    for (int back = 0; back <= 2; back++) {
      final DateTime day = DateTime(t.year, t.month, t.day - back);
      final DateTime wakeAt = wakeOn(day).on(day);
      final Clock_Time bed = bedOn(day);
      DateTime bedAt = bed.on(day);
      if (!bedAt.isAfter(wakeAt)) bedAt = bed.on(DateTime(day.year, day.month, day.day + 1)); // bedtime after midnight
      if (!wakeAt.isAfter(t)) return (wakeAt: wakeAt, bedAt: bedAt);
    }
    final DateTime day = DateTime(t.year, t.month, t.day - 1);
    return (wakeAt: wakeOn(day).on(day), bedAt: bedOn(day).on(DateTime(t.year, t.month, t.day)));
  }

  bool isAsleepAt(DateTime t) => restPhaseAt(t) == Rest_Phase.asleep;

  Rest_Phase restPhaseAt(DateTime t) {
    final w = _windowFor(t);
    if (!t.isBefore(w.bedAt)) return Rest_Phase.asleep;
    if (t.isBefore(w.wakeAt.add(wakeUpLength))) return Rest_Phase.waking;
    if (!t.isBefore(w.bedAt.subtract(windDownLength))) return Rest_Phase.windingDown;
    return Rest_Phase.awake;
  }

  /// The next wake time strictly after [from].
  DateTime nextWake(DateTime from) {
    for (int add = 0; add <= 2; add++) {
      final DateTime day = DateTime(from.year, from.month, from.day + add);
      final DateTime at = wakeOn(day).on(day);
      if (at.isAfter(from)) return at;
    }
    return wakeOn(from).on(DateTime(from.year, from.month, from.day + 3));
  }

  /// The next bedtime strictly after [from].
  DateTime nextBed(DateTime from) {
    for (int back = -1; back <= 2; back++) {
      final DateTime day = DateTime(from.year, from.month, from.day + back);
      final DateTime wakeAt = wakeOn(day).on(day);
      DateTime bedAt = bedOn(day).on(day);
      if (!bedAt.isAfter(wakeAt)) bedAt = bedOn(day).on(DateTime(day.year, day.month, day.day + 1));
      if (bedAt.isAfter(from)) return bedAt;
    }
    return bedOn(from).on(DateTime(from.year, from.month, from.day + 1));
  }

  /// How long someone sleeps on a weeknight.
  Duration get sleepLength => Duration(minutes: bed.minutesUntil(wake));

  /// Guesses a schedule from moments someone used the app (or the phone): for each day, the first activity
  /// after 4 AM is taken as waking up and the last activity before 4 AM the next morning as going to bed;
  /// the medians across days are returned. Needs activity on at least [minDays] days, otherwise null.
  static Sleep_Schedule? estimateFromActivity(Iterable<DateTime> activity, { int minDays = 3 }) {
    const int dayStartsAt = 4 * 60; // minutes; activity before 4 AM counts toward the previous evening
    final Map<int, List<int>> byDay = <int, List<int>>{}; // day index -> minutes since that day's 00:00 (can exceed 1440)
    for (final DateTime t in activity) {
      final DateTime local = t.toLocal();
      int minutes = local.hour * 60 + local.minute;
      DateTime day = DateTime(local.year, local.month, local.day);
      if (minutes < dayStartsAt) {
        day = DateTime(day.year, day.month, day.day - 1);
        minutes += Clock_Time.minutesPerDay;
      }
      final int key = DateTime.utc(day.year, day.month, day.day).millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;
      (byDay[key] ??= <int>[]).add(minutes);
    }
    if (byDay.length < minDays) return null;
    final List<int> wakes = <int>[], beds = <int>[];
    for (final List<int> mins in byDay.values) {
      mins.sort();
      wakes.add(mins.first);
      beds.add(mins.last);
    }
    int median(List<int> v) { v.sort(); return v[v.length ~/ 2]; }
    int roundTo15(int m) => ((m + 7) ~/ 15) * 15;
    return Sleep_Schedule(
      wake: Clock_Time.fromMinutes(roundTo15(median(wakes))),
      bed: Clock_Time.fromMinutes(roundTo15(median(beds))),
    );
  }

  Sleep_Schedule copyWith({ Clock_Time? wake, Clock_Time? bed, Clock_Time? weekendWake, Clock_Time? weekendBed }) => Sleep_Schedule(
    wake: wake ?? this.wake,
    bed: bed ?? this.bed,
    weekendWake: weekendWake ?? this.weekendWake,
    weekendBed: weekendBed ?? this.weekendBed,
    windDownLength: windDownLength,
    wakeUpLength: wakeUpLength,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'wake': wake.format(),
    'bed': bed.format(),
    if (weekendWake != null) 'weekendWake': weekendWake!.format(),
    if (weekendBed != null) 'weekendBed': weekendBed!.format(),
    'windDownMinutes': windDownLength.inMinutes,
    'wakeUpMinutes': wakeUpLength.inMinutes,
  };

  static Sleep_Schedule? fromJson(Map<String, dynamic>? json) {
    if (json == null) return null;
    final Clock_Time? wake = Clock_Time.tryParse(json['wake'] as String?);
    final Clock_Time? bed = Clock_Time.tryParse(json['bed'] as String?);
    if (wake == null || bed == null) return null;
    return Sleep_Schedule(
      wake: wake,
      bed: bed,
      weekendWake: Clock_Time.tryParse(json['weekendWake'] as String?),
      weekendBed: Clock_Time.tryParse(json['weekendBed'] as String?),
      windDownLength: Duration(minutes: (json['windDownMinutes'] as num?)?.toInt() ?? 45),
      wakeUpLength: Duration(minutes: (json['wakeUpMinutes'] as num?)?.toInt() ?? 30),
    );
  }

  @override
  String toString() => 'Sleep_Schedule(wake ${wake.label}, bed ${bed.label})';
}
