import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:communist_plant/rem/sleep_schedule.dart';
import 'package:communist_plant/services/notification_service.dart';
import 'package:communist_plant/storage/file_storage.dart';

/// Suggested habit categories. Apps may use their own strings.
abstract final class Habit_Category {
  static const String hygiene = 'hygiene';
  static const String health = 'health';     // exercise, water, sleep, meds
  static const String work = 'work';
  static const String study = 'study';
  static const String home = 'home';         // chores
  static const String mind = 'mind';         // journaling, meditation, gratitude
  static const String social = 'social';
  static const String other = 'other';

  static const List<String> all = <String>[ hygiene, health, work, study, home, mind, social, other ];
}

/// Something the user wants to do regularly ("Brush teeth", twice a day, every day, reminders at 8:00).
class Habit {
  Habit({
    required this.id,
    required this.name,
    this.category = Habit_Category.other,
    Set<int>? days,
    this.remindAt,
    this.targetPerDay = 1,
    this.coach,
    this.proofConcept,
    this.isArchived = false,
    this.isOneOff = false,
    this.dueDate,
    List<DateTime>? checkIns,
    List<int>? notificationIds,
    DateTime? createdAt,
  }) : days = days ?? <int>{ 1, 2, 3, 4, 5, 6, 7 },
       checkIns = checkIns ?? <DateTime>[],
       notificationIds = notificationIds ?? <int>[],
       createdAt = createdAt ?? DateTime.now();

  final String id;
  String name;
  String category;
  /// DateTime.monday ... DateTime.sunday it's due on (all 7 = daily).
  Set<int> days;
  /// When to remind (null: no reminder).
  Clock_Time? remindAt;
  /// How many check-ins make a day complete (e.g. brushing twice).
  int targetPerDay;
  /// Who nags about it (a companion id), if anyone.
  String? coach;
  /// A thing a photo should show to count as proof (an Object_Spotter concept, e.g. "toothbrush"). Optional.
  String? proofConcept;
  bool isArchived;
  /// A plain reminder rather than a habit: due once on [dueDate], archived once done.
  bool isOneOff;
  DateTime? dueDate;
  final List<DateTime> checkIns;
  /// Scheduled notification ids (so they can be cancelled).
  List<int> notificationIds;
  final DateTime createdAt;

  static DateTime _day(DateTime t) => DateTime(t.year, t.month, t.day);

  bool get isDaily => days.length == 7;

  bool isDueOn(DateTime day) {
    if (isArchived) return false;
    if (isOneOff) return dueDate != null && _day(dueDate!) == _day(day);
    return days.contains(day.weekday) && !_day(day).isBefore(_day(createdAt));
  }

  int countOn(DateTime day) {
    final DateTime d = _day(day);
    return checkIns.where((t) => _day(t) == d).length;
  }

  bool isDoneOn(DateTime day) => countOn(day) >= targetPerDay;

  /// Consecutive due days completed, ending today (or yesterday, while today is still open).
  /// Days the habit isn't due on are skipped, so a weekday habit keeps its streak over the weekend.
  int currentStreak([ DateTime? now ]) {
    final DateTime today = _day(now ?? DateTime.now());
    int streak = 0;
    DateTime d = today;
    if (isDueOn(d) && !isDoneOn(d)) d = DateTime(d.year, d.month, d.day - 1); // today isn't over yet
    final DateTime start = _day(createdAt);
    while (!d.isBefore(start)) {
      if (isDueOn(d)) {
        if (!isDoneOn(d)) break;
        streak++;
      }
      d = DateTime(d.year, d.month, d.day - 1);
    }
    return streak;
  }

  /// The longest run of completed due days ever.
  int bestStreak([ DateTime? now ]) {
    final DateTime today = _day(now ?? DateTime.now());
    int best = 0, run = 0;
    for (DateTime d = _day(createdAt); !d.isAfter(today); d = DateTime(d.year, d.month, d.day + 1)) {
      if (!isDueOn(d)) continue;
      if (isDoneOn(d)) {
        run++;
        if (run > best) best = run;
      } else if (d != today) {
        run = 0;
      }
    }
    return best;
  }

  /// Share of due days completed over the last [days] days (0.0 - 1.0). Today counts only once done.
  double completionRate({ int days = 30, DateTime? now }) {
    final DateTime today = _day(now ?? DateTime.now());
    int due = 0, done = 0;
    for (int back = 0; back < days; back++) {
      final DateTime d = DateTime(today.year, today.month, today.day - back);
      if (d.isBefore(_day(createdAt))) break;
      if (!isDueOn(d)) continue;
      if (d == today && !isDoneOn(d)) continue;
      due++;
      if (isDoneOn(d)) done++;
    }
    return (due == 0) ? 0.0 : done / due;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id, 'name': name, 'category': category, 'days': (days.toList()..sort()),
    if (remindAt != null) 'remindAt': remindAt!.format(),
    'targetPerDay': targetPerDay,
    if (coach != null) 'coach': coach,
    if (proofConcept != null) 'proofConcept': proofConcept,
    if (isArchived) 'archived': true,
    if (isOneOff) 'oneOff': true,
    if (dueDate != null) 'dueDate': dueDate!.toUtc().toIso8601String(),
    'checkIns': checkIns.map((t) => t.toUtc().toIso8601String()).toList(),
    'notificationIds': notificationIds,
    'createdAt': createdAt.toUtc().toIso8601String(),
  };

  factory Habit.fromJson(Map<String, dynamic> json) => Habit(
    id: json['id']?.toString() ?? '',
    name: json['name'] as String? ?? '',
    category: json['category'] as String? ?? Habit_Category.other,
    days: (json['days'] as List?)?.whereType<num>().map((n) => n.toInt()).toSet(),
    remindAt: Clock_Time.tryParse(json['remindAt'] as String?),
    targetPerDay: (json['targetPerDay'] as num?)?.toInt() ?? 1,
    coach: json['coach'] as String?,
    proofConcept: json['proofConcept'] as String?,
    isArchived: json['archived'] == true,
    isOneOff: json['oneOff'] == true,
    dueDate: DateTime.tryParse(json['dueDate'] as String? ?? '')?.toLocal(),
    checkIns: (json['checkIns'] as List?)?.whereType<String>().map((s) => DateTime.tryParse(s)?.toLocal()).whereType<DateTime>().toList(),
    notificationIds: (json['notificationIds'] as List?)?.whereType<num>().map((n) => n.toInt()).toList(),
    createdAt: DateTime.tryParse(json['createdAt'] as String? ?? '')?.toLocal(),
  );
}

/// What a check-in achieved, for celebrating it.
class Habit_Check_In {
  const Habit_Check_In(this.habit, { required this.countToday, required this.completedToday, required this.streak, required this.isNewBest });

  final Habit habit;
  final int countToday;
  /// True when this check-in finished the day's target.
  final bool completedToday;
  final int streak;
  final bool isNewBest;

  /// 3, 7, 14, 21, 30, 50, 100, 365...
  bool get isMilestone => completedToday && const <int>{ 3, 7, 14, 21, 30, 50, 75, 100, 150, 200, 365 }.contains(streak);
}

/// Habits and reminders on disk, with check-ins, streaks and OS notifications.
/// Reminders are scheduled through [notifications] when one is given (and cancelled when habits change).
class Habit_Tracker extends ChangeNotifier {
  Habit_Tracker(this.storage, { this.notifications, this.fileName = 'habits', this.reminderText });

  final File_Storage storage;
  Notification_Service? notifications;
  final String fileName;
  /// Title and body for a habit's reminder notifications. Defaults to ("Reminder", habit name).
  ({String title, String body}) Function(Habit habit)? reminderText;

  Future<void> load() async {
    final List<Map<String, dynamic>> raw = await storage.readEntries(fileName);
    _habits
      ..clear()
      ..addAll(raw.map(Habit.fromJson).where((h) => h.name.trim().isNotEmpty));
    notifyListeners();
  }

  List<Habit> get habits => List<Habit>.unmodifiable(_habits);
  List<Habit> get active => _habits.where((h) => !h.isArchived).toList();

  Habit? byId(String id) {
    for (final Habit h in _habits) if (h.id == id) return h;
    return null;
  }

  /// Due on [day] (default today), not archived.
  List<Habit> dueOn([ DateTime? day ]) => active.where((h) => h.isDueOn(day ?? DateTime.now())).toList();

  /// Due on [day] and not finished yet, earliest reminder first.
  List<Habit> pendingOn([ DateTime? day ]) {
    final DateTime d = day ?? DateTime.now();
    return dueOn(d).where((h) => !h.isDoneOn(d)).toList()
      ..sort((a, b) => (a.remindAt?.minutes ?? 9999).compareTo(b.remindAt?.minutes ?? 9999));
  }

  /// Pending habits whose reminder time has already passed today.
  List<Habit> overdue([ DateTime? now ]) {
    final DateTime t = now ?? DateTime.now();
    return pendingOn(t).where((h) => h.remindAt != null && h.remindAt!.on(t).isBefore(t)).toList();
  }

  /// "3 of 5 done"
  ({int done, int due}) progressOn([ DateTime? day ]) {
    final DateTime d = day ?? DateTime.now();
    final List<Habit> due = dueOn(d);
    return (done: due.where((h) => h.isDoneOn(d)).length, due: due.length);
  }

  /// Creates a habit (and schedules its reminders).
  Future<Habit> add(String name, {
    String category = Habit_Category.other,
    Set<int>? days,
    Clock_Time? remindAt,
    int targetPerDay = 1,
    String? coach,
    String? proofConcept,
  }) async {
    final Habit habit = Habit(id: _newId(), name: name.trim(), category: category, days: days, remindAt: remindAt,
        targetPerDay: (targetPerDay < 1) ? 1 : targetPerDay, coach: coach, proofConcept: proofConcept);
    _habits.add(habit);
    await scheduleReminders(habit);
    await _save();
    return habit;
  }

  /// A one-time reminder at [at], kept with the habits so it shows in "today" and can be checked off.
  Future<Habit> addReminder(String name, DateTime at, { String? coach, String category = Habit_Category.other }) async {
    final Habit habit = Habit(id: _newId(), name: name.trim(), category: category, remindAt: Clock_Time.of(at),
        coach: coach, isOneOff: true, dueDate: at);
    _habits.add(habit);
    final Notification_Service? n = notifications;
    if (n != null && at.isAfter(DateTime.now())) {
      final ({String title, String body}) text = _textFor(habit);
      try { habit.notificationIds = <int>[ await n.scheduleAt(at, text.title, text.body, payload: 'habit:${habit.id}') ]; }
      catch (e) { debugPrint('Habit_Tracker: could not schedule "${habit.name}": $e'); }
    }
    await _save();
    return habit;
  }

  /// Saves edits made to [habit] and reschedules its reminders.
  Future<void> update(Habit habit) async {
    await cancelReminders(habit);
    if (!habit.isArchived && !habit.isOneOff) await scheduleReminders(habit);
    await _save();
  }

  Future<void> archive(Habit habit, [ bool archived = true ]) async {
    habit.isArchived = archived;
    await update(habit);
  }

  Future<void> remove(Habit habit) async {
    await cancelReminders(habit);
    _habits.remove(habit);
    await _save();
  }

  /// Records doing [habit] at [at] (default now). A one-off reminder is archived once done.
  Future<Habit_Check_In> checkIn(Habit habit, { DateTime? at }) async {
    final DateTime t = at ?? DateTime.now();
    final int bestBefore = habit.bestStreak(t);
    final bool wasDone = habit.isDoneOn(t);
    habit.checkIns.add(t);
    final bool done = habit.isDoneOn(t);
    if (habit.isOneOff && done) {
      habit.isArchived = true;
      await cancelReminders(habit);
    }
    await _save();
    final int streak = habit.currentStreak(t);
    return Habit_Check_In(habit, countToday: habit.countOn(t), completedToday: done && !wasDone, streak: streak, isNewBest: done && !wasDone && streak > bestBefore);
  }

  /// Removes the latest check-in on [day] (default today).
  Future<bool> undoCheckIn(Habit habit, [ DateTime? day ]) async {
    final DateTime d = Habit._day(day ?? DateTime.now());
    for (int i = habit.checkIns.length - 1; i >= 0; i--) {
      if (Habit._day(habit.checkIns[i]) == d) {
        habit.checkIns.removeAt(i);
        if (habit.isOneOff && habit.isArchived) habit.isArchived = false;
        await _save();
        return true;
      }
    }
    return false;
  }

  // ------------ Reminders ------------ //

  /// Schedules [habit]'s notifications: one daily notification, or one weekly per due day.
  Future<void> scheduleReminders(Habit habit) async {
    final Notification_Service? n = notifications;
    final Clock_Time? t = habit.remindAt;
    if (n == null || t == null || habit.isArchived || habit.isOneOff) return;
    final ({String title, String body}) text = _textFor(habit);
    final List<int> ids = <int>[];
    try {
      if (habit.isDaily) {
        ids.add(await n.scheduleDaily(t.hour, t.minute, text.title, text.body, payload: 'habit:${habit.id}'));
      } else {
        for (final int day in habit.days.toList()..sort()) {
          ids.add(await n.scheduleWeekly(day, t.hour, t.minute, text.title, text.body, payload: 'habit:${habit.id}'));
        }
      }
    } catch (e) {
      debugPrint('Habit_Tracker: could not schedule reminders for "${habit.name}": $e');
    }
    habit.notificationIds = ids;
  }

  Future<void> cancelReminders(Habit habit) async {
    final Notification_Service? n = notifications;
    if (n != null) for (final int id in habit.notificationIds) await n.cancel(id);
    habit.notificationIds = <int>[];
  }

  /// Cancels and reschedules every reminder (e.g. after the reminder wording changed).
  Future<void> rescheduleAll() async {
    for (final Habit h in _habits) {
      await cancelReminders(h);
      await scheduleReminders(h);
    }
    await _save();
  }

  ({String title, String body}) _textFor(Habit habit) => reminderText?.call(habit) ?? (title: 'Reminder', body: habit.name);

  Future<void> _save() async {
    await storage.writeJson(fileName, _habits.map((h) => h.toJson()).toList());
    notifyListeners();
  }

  String _newId() {
    _counter = (_counter + 1) % 1296;
    return 'h${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${_counter.toRadixString(36)}';
  }

  final List<Habit> _habits = <Habit>[];
  int _counter = 0;
}
