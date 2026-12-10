import 'package:communist_plant/rem/sleep_schedule.dart';

/// "Remind me to stretch every weekday at 3pm" → task "stretch", time 15:00, days Monday - Friday.
class Reminder_Intent {
  const Reminder_Intent(this.task, { this.time, this.days = const <int>{}, this.date });

  /// What to be reminded of ("stretch", "call mom").
  final String task;
  /// When during the day. Null: the caller picks (e.g. the next round hour).
  final Clock_Time? time;
  /// DateTime.monday ... DateTime.sunday for repeating reminders; empty for a one-off.
  final Set<int> days;
  /// The day of a one-off reminder ("today", "tomorrow"). Null with no [days]: the next time [time] comes around.
  final DateTime? date;

  bool get isRepeating => days.isNotEmpty;
  bool get isDaily => days.length == 7;

  /// When a one-off reminder should fire, from [now]: [date] at [time], or the next [time] after [now].
  /// Without a time, a one-off fires an hour from now.
  DateTime nextOccurrence(DateTime now) {
    final Clock_Time? t = time;
    if (t == null) return (date != null && date!.isAfter(now)) ? DateTime(date!.year, date!.month, date!.day, 9) : now.add(const Duration(hours: 1));
    if (date != null) return t.on(date!);
    final DateTime today = t.on(now);
    return today.isAfter(now) ? today : t.on(DateTime(now.year, now.month, now.day + 1));
  }

  @override
  String toString() => 'Reminder_Intent("$task", time: $time, days: $days, date: $date)';
}

/// Recognizes a few everyday requests in plain text, offline and instantly, so an app can act on them
/// (save a note, set a reminder, search notes, start a quiz, fetch news, look something up online) before or instead of asking a model.
/// Every method returns null when the text isn't that kind of request.
class Intent_Parser {
  // ------------ Notes ------------ //

  static final RegExp _note = RegExp(
    r"^\s*(?:hey\s+\w+[,!]?\s+)?(?:please\s+)?(?:(?:take|make)\s+(?:a\s+)?note(?:\s+(?:that|of))?|note(?:\s+(?:that|down))?|jot\s+(?:this\s+)?down|write\s+(?:this\s+)?down|remember\s+that|remember\s*:|save\s+(?:this|a\s+note)|add\s+(?:a\s+)?note)\s*[:,\-]?\s+(.+)$",
    caseSensitive: false, dotAll: true);

  /// "note: buy milk", "remember that Sam's birthday is May 3rd", "jot down ..." → the note text.
  static String? parseNote(String text) {
    final Match? m = _note.firstMatch(text);
    final String? body = m?.group(1)?.trim();
    return (body == null || body.isEmpty) ? null : body;
  }

  // ------------ Reminders ------------ //

  static final RegExp _remind = RegExp(r"\bremind\s+me\b\s*(?:(?:to|about|that|of)\b)?\s*(.*)$", caseSensitive: false, dotAll: true);

  /// "remind me to drink water every 2 hours" is not supported (intervals); everything with a time of day,
  /// days of the week, "every day", "weekdays", "weekends", "today", "tonight" or "tomorrow" is.
  static Reminder_Intent? parseReminder(String text, { DateTime? now }) {
    final Match? m = _remind.firstMatch(text);
    if (m == null) return null;
    final DateTime today = now ?? DateTime.now();
    String rest = m.group(1) ?? '';

    // both are found in the original text: "every night" is a time (20:00) *and* a repeat (daily)
    final ({Clock_Time time, String matched})? found = findTime(rest);
    final ({Set<int> days, List<String> matched}) dayInfo = findDays(rest);
    if (found != null) rest = rest.replaceFirst(found.matched, ' ');
    for (final String phrase in dayInfo.matched) rest = rest.replaceFirst(phrase, ' ');

    DateTime? date;
    final RegExp tomorrow = RegExp(r'\btomorrow\b', caseSensitive: false);
    final RegExp todayWord = RegExp(r'\b(?:today|later today)\b', caseSensitive: false);
    if (tomorrow.hasMatch(rest)) {
      date = DateTime(today.year, today.month, today.day + 1);
      rest = rest.replaceFirst(tomorrow, ' ');
    } else if (todayWord.hasMatch(rest)) {
      date = DateTime(today.year, today.month, today.day);
      rest = rest.replaceFirst(todayWord, ' ');
    } else if (dayInfo.days.isEmpty) {
      final ({int weekday, String matched})? one = findWeekday(rest); // "on friday": the coming Friday
      if (one != null) {
        int ahead = (one.weekday - today.weekday + 7) % 7;
        if (ahead == 0 && (found == null || !found.time.on(today).isAfter(today))) ahead = 7; // today's already passed
        date = DateTime(today.year, today.month, today.day + ahead);
        rest = rest.replaceFirst(one.matched, ' ');
      }
    }

    // "remind me at 9 to call mom" leaves "to call mom"; trailing connectors are dropped too
    String task = rest.replaceAll(RegExp(r'\s+'), ' ').trim();
    task = task.replaceFirst(RegExp(r'^(?:to|about|that|of|at|on|every|and)\s+', caseSensitive: false), '');
    task = task.replaceFirst(RegExp(r'\s+(?:at|on|every|by|and)\s*$', caseSensitive: false), '');
    task = task.replaceAll(RegExp(r'^[\s,.;:!-]+|[\s,.;:!?-]+$'), '');
    if (task.isEmpty) return null;
    return Reminder_Intent(task, time: found?.time, days: (date != null) ? const <int>{} : dayInfo.days, date: date);
  }

  static final List<(RegExp, Clock_Time)> _timeWords = <(RegExp, Clock_Time)>[
    (RegExp(r'\b(?:at\s+)?noon\b', caseSensitive: false), const Clock_Time(12)),
    (RegExp(r'\b(?:at\s+)?midnight\b', caseSensitive: false), const Clock_Time(0)),
    (RegExp(r'\bin\s+the\s+morning\b|\bevery\s+morning\b|\bmornings\b|\bthis\s+morning\b', caseSensitive: false), const Clock_Time(8)),
    (RegExp(r'\bin\s+the\s+afternoon\b|\bthis\s+afternoon\b|\bafternoons\b', caseSensitive: false), const Clock_Time(14)),
    (RegExp(r'\bin\s+the\s+evening\b|\bthis\s+evening\b|\bevery\s+evening\b|\bevenings\b', caseSensitive: false), const Clock_Time(19)),
    (RegExp(r'\btonight\b|\bevery\s+night\b|\bat\s+night\b', caseSensitive: false), const Clock_Time(20)),
  ];

  static final RegExp _clockPhrase = RegExp(
    r'\b(?:at\s+|by\s+|around\s+)?(\d{1,2})(?::(\d{2}))?\s*(a\.?m\.?|p\.?m\.?)(?=$|[\s,.;!?])|\b(?:at|by|around)\s+(\d{1,2})(?::(\d{2}))?\b|\b(\d{1,2}):(\d{2})\b',
    caseSensitive: false);

  /// The first time of day in [text] and the exact phrase it came from (so callers can cut it out).
  /// "at 7" without am/pm means 7 PM when the hour is 1 - 6 ("at 5" for most reminders is 5 PM).
  static ({Clock_Time time, String matched})? findTime(String text) {
    final Match? m = _clockPhrase.firstMatch(text);
    if (m != null) {
      int hour;
      int minute;
      String? meridiem;
      if (m.group(1) != null) {
        hour = int.parse(m.group(1)!); minute = int.tryParse(m.group(2) ?? '') ?? 0; meridiem = m.group(3);
      } else if (m.group(4) != null) {
        hour = int.parse(m.group(4)!); minute = int.tryParse(m.group(5) ?? '') ?? 0;
      } else {
        hour = int.parse(m.group(6)!); minute = int.parse(m.group(7)!);
      }
      Clock_Time? t;
      if (meridiem != null) {
        t = Clock_Time.tryParse('$hour:${minute.toString().padLeft(2, '0')} $meridiem');
      } else if (hour <= 23 && minute <= 59) {
        if (hour >= 1 && hour <= 6 && m.group(6) == null) hour += 12; // "at 5" → 5 PM
        t = Clock_Time(hour, minute);
      }
      if (t != null) return (time: t, matched: m.group(0)!);
    }
    for (final (RegExp re, Clock_Time t) in _timeWords) {
      final Match? w = re.firstMatch(text);
      if (w != null) return (time: t, matched: w.group(0)!);
    }
    return null;
  }

  static const List<String> _dayNames = <String>['monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday'];

  /// Repeating days in [text]: "every day" / "daily" (all 7), "weekdays", "weekends", "every monday",
  /// "on tuesdays and thursdays"... with the phrases matched.
  static ({Set<int> days, List<String> matched}) findDays(String text) {
    final Set<int> days = <int>{};
    final List<String> matched = <String>[];
    void take(RegExp re, Iterable<int> add) {
      for (final Match m in re.allMatches(text)) { matched.add(m.group(0)!); days.addAll(add); }
    }
    take(RegExp(r'\b(?:every\s*day|everyday|each\s+day|daily|every\s+morning|every\s+evening|every\s+night)\b', caseSensitive: false), <int>[1, 2, 3, 4, 5, 6, 7]);
    take(RegExp(r'\b(?:(?:every|on|each)\s+)?week\s*days\b|\bevery\s+weekday\b', caseSensitive: false), <int>[1, 2, 3, 4, 5]);
    take(RegExp(r'\b(?:(?:every|on)\s+)?weekends?\b', caseSensitive: false), <int>[6, 7]);
    for (int i = 0; i < _dayNames.length; i++) { // full names only: "sun" and "sat" are ordinary words
      // "every friday", "on fridays" repeat; a lone "friday" is a one-off (see findWeekday)
      take(RegExp('\\b(?:every|each)\\s+${_dayNames[i]}s?\\b|\\b(?:on\\s+)?${_dayNames[i]}s\\b', caseSensitive: false), <int>[i + 1]);
    }
    // "every morning" etc. are also time words; they stay listed once
    return (days: days, matched: matched);
  }

  /// A single weekday ("on friday", "this friday", "next friday") → its number and the phrase.
  static ({int weekday, String matched})? findWeekday(String text) {
    for (int i = 0; i < _dayNames.length; i++) {
      final Match? m = RegExp('\\b(?:(?:on|this|next)\\s+)?${_dayNames[i]}\\b', caseSensitive: false).firstMatch(text);
      if (m != null) return (weekday: i + 1, matched: m.group(0)!);
    }
    return null;
  }

  // ------------ Recall, quiz, news ------------ //

  static final RegExp _recall = RegExp(
    r"\b(?:what\s+did\s+i\s+(?:note|write|say|save|jot)(?:\s+down)?|find\s+(?:my\s+)?notes?|search\s+(?:my\s+)?notes?|look\s+up\s+(?:my\s+)?notes?|do\s+you\s+remember|did\s+i\s+(?:note|write|save)\s+anything)\s*(?:about|on|for|regarding|when|what|that)?\s*(.*)$",
    caseSensitive: false, dotAll: true);

  /// "what did I note about the dentist?" → "the dentist". Empty string: a general "what did I note".
  static String? parseRecall(String text) {
    final Match? m = _recall.firstMatch(text);
    if (m == null) return null;
    return (m.group(1) ?? '').replaceAll(RegExp(r'[?.!]+$'), '').trim();
  }

  static final RegExp _quiz = RegExp(r"\b(?:quiz|test)\s+me\b\s*(?:on|about|in)?\s*(.*)$", caseSensitive: false, dotAll: true);

  /// "quiz me on the French revolution" → "the French revolution"; "quiz me!" → "".
  static String? parseQuizTopic(String text) {
    final Match? m = _quiz.firstMatch(text);
    if (m == null) return null;
    return (m.group(1) ?? '').replaceAll(RegExp(r'[?.!]+$'), '').trim();
  }

  // "good news, I passed!" is not a request, so a bare "news" needs a lead-in or a topic after it
  static final RegExp _news = RegExp(
    r"\b(?:(?:any|the|latest|today'?s|recent|world|top|some)\s+(?:news|headlines)|headlines|news(?=\s+(?:about|on|regarding|today))|what'?s\s+(?:happening|going\s+on)\s+(?:in\s+the\s+world|today|out\s+there)|catch\s+me\s+up|fill\s+me\s+in)\b(?:\s+(?:about|on|in|from|regarding)\s+(.+))?",
    caseSensitive: false, dotAll: true);

  /// "any news about space?" → "space"; "what's the news" → "".
  static String? parseNewsTopic(String text) {
    final Match? m = _news.firstMatch(text);
    if (m == null) return null;
    return (m.group(1) ?? '').replaceAll(RegExp(r'[?.!]+$'), '').trim();
  }

  // ------------ Web lookups ------------ //

  static final RegExp _search = RegExp(
    r"\b(?:look\s+(?:it\s+|that\s+|this\s+)?up(?:\s+online)?|search\s+(?:the\s+)?(?:web|internet|online)(?:\s+for)?|search\s+for|find\s+out\s+online|check\s+online(?:\s+for)?)\b(?!\s+(?:in\s+)?(?:my\s+)?notes?\b)[\s:,]*(.*)$",
    caseSensitive: false, dotAll: true);
  static final RegExp _google = RegExp(r"^\s*(?:(?:hey|ok|okay|please|can\s+you|could\s+you|would\s+you)[\s,]+)*google\s+(.+)$", caseSensitive: false, dotAll: true);
  static final RegExp _latest = RegExp(r"\bwhat'?s\s+(?:the\s+)?latest\s+(?:on|with|about|in)\s+(.+)$", caseSensitive: false, dotAll: true);

  /// "look up the tallest building in Chicago" → "the tallest building in Chicago"; "google cheap flights" →
  /// "cheap flights"; "what's the latest on the Mars rover?" → "the Mars rover"; "look it up" → "" (look up what
  /// was just asked). Null when [text] isn't asking to look something up online ("search my notes" is [parseRecall]'s).
  static String? parseSearchQuery(String text) {
    final Match? m = _google.firstMatch(text) ?? _latest.firstMatch(text) ?? _search.firstMatch(text);
    if (m == null) return null;
    String q = (m.group(1) ?? '').trim();
    q = q.replaceFirst(RegExp(r"^(?:up|for|about|on)\s+", caseSensitive: false), '');
    q = q.replaceFirst(RegExp(r"[\s,]*(?:for\s+me|online|on\s+the\s+(?:web|internet)|please)[\s?.!]*$", caseSensitive: false), '');
    return q.replaceAll(RegExp(r'[?.!]+$'), '').trim();
  }

  static final RegExp _questionStart = RegExp(r"^\s*(?:who|what|when|where|which|how|is|are|was|were|did|does|do|will|has|have|can)\b", caseSensitive: false);
  static final RegExp _timely = RegExp(
    r"\b(?:today|tonight|yesterday|this\s+(?:week|weekend|month|year|season|morning|evening)|last\s+night|right\s+now|currently|current|latest|recent(?:ly)?|newest|upcoming|next\s+(?:game|match|election|episode|launch)|score|won|winner|weather|forecast|prices?|stock|released?|election|elected|president|ceo|prime\s+minister|20[2-3]\d)\b",
    caseSensitive: false);
  static final RegExp _personal = RegExp(r"\b(?:i|i'm|i've|me|my|mine|we|our|us)\b", caseSensitive: false);

  /// A question about the world as it is now ("who won the game last night?", "what's the weather today?"),
  /// which a model can't answer from memory: worth a web lookup. Questions about the user themselves don't count.
  static bool isTimelyQuestion(String text) {
    final String t = text.trim();
    if (t.isEmpty || _personal.hasMatch(t)) return false;
    final bool question = t.endsWith('?') || _questionStart.hasMatch(t);
    return question && _timely.hasMatch(t);
  }
}
