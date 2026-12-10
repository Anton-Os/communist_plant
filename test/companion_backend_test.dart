import 'dart:io';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';

import 'package:communist_plant/communist_plant.dart';

// 2026-11-30 is a Monday.
final DateTime monday = DateTime(2026, 11, 30);
DateTime at(int day, int hour, [ int minute = 0 ]) => DateTime(2026, 11, day, hour, minute);

void main() {
  group('Clock_Time', () {
    test('parses everyday times', () {
      expect(Clock_Time.tryParse('7pm'), const Clock_Time(19));
      expect(Clock_Time.tryParse('7:30 am'), const Clock_Time(7, 30));
      expect(Clock_Time.tryParse('12am'), const Clock_Time(0));
      expect(Clock_Time.tryParse('12 p.m.'), const Clock_Time(12));
      expect(Clock_Time.tryParse('19.30'), const Clock_Time(19, 30));
      expect(Clock_Time.tryParse('07:05'), const Clock_Time(7, 5));
      expect(Clock_Time.tryParse('noon'), const Clock_Time(12));
      expect(Clock_Time.tryParse('25:00'), isNull);
      expect(Clock_Time.tryParse('13pm'), isNull);
      expect(Clock_Time.tryParse('soon'), isNull);
    });

    test('formats and wraps', () {
      expect(const Clock_Time(19, 5).label, '7:05 PM');
      expect(const Clock_Time(0).label, '12:00 AM');
      expect(const Clock_Time(7).format(), '07:00');
      expect(Clock_Time.fromMinutes(1500), const Clock_Time(1));
      expect(const Clock_Time(23).minutesUntil(const Clock_Time(7)), 8 * 60);
    });
  });

  group('Sleep_Schedule', () {
    const Sleep_Schedule normal = Sleep_Schedule(wake: Clock_Time(7), bed: Clock_Time(23));

    test('rest phases through a day', () {
      expect(normal.restPhaseAt(at(30, 3)), Rest_Phase.asleep);
      expect(normal.restPhaseAt(at(30, 7, 10)), Rest_Phase.waking);
      expect(normal.restPhaseAt(at(30, 12)), Rest_Phase.awake);
      expect(normal.restPhaseAt(at(30, 22, 30)), Rest_Phase.windingDown);
      expect(normal.restPhaseAt(at(30, 23, 30)), Rest_Phase.asleep);
    });

    test('a bedtime after midnight', () {
      const Sleep_Schedule late = Sleep_Schedule(wake: Clock_Time(9), bed: Clock_Time(1, 30));
      expect(late.restPhaseAt(at(30, 0, 30)), Rest_Phase.awake);
      expect(late.restPhaseAt(at(30, 1, 0)), Rest_Phase.windingDown);
      expect(late.restPhaseAt(at(30, 2, 0)), Rest_Phase.asleep);
      expect(late.restPhaseAt(at(30, 8, 59)), Rest_Phase.asleep);
      expect(late.nextBed(at(30, 12)), DateTime(2026, 12, 1, 1, 30));
      expect(late.sleepLength, const Duration(hours: 7, minutes: 30));
    });

    test('next wake and bedtime', () {
      expect(normal.nextWake(at(30, 12)), DateTime(2026, 12, 1, 7));
      expect(normal.nextWake(at(30, 5)), at(30, 7));
      expect(normal.nextBed(at(30, 12)), at(30, 23));
    });

    test('weekend lie-ins', () {
      const Sleep_Schedule weekend = Sleep_Schedule(wake: Clock_Time(7), bed: Clock_Time(23), weekendWake: Clock_Time(10));
      expect(weekend.restPhaseAt(DateTime(2026, 12, 5, 8)), Rest_Phase.asleep); // Saturday
      expect(weekend.restPhaseAt(DateTime(2026, 12, 4, 8)), Rest_Phase.awake); // Friday
    });

    test('learns a schedule from activity', () {
      final List<DateTime> activity = <DateTime>[
        at(23, 7, 0), at(23, 12), at(23, 23, 0),
        at(24, 7, 15), at(24, 13), at(24, 23, 30),
        at(25, 6, 45), at(25, 18), DateTime(2026, 11, 26, 0, 30), // went to bed after midnight
      ];
      final Sleep_Schedule? learned = Sleep_Schedule.estimateFromActivity(activity);
      expect(learned?.wake, const Clock_Time(7));
      expect(learned?.bed, const Clock_Time(23, 30));
      expect(Sleep_Schedule.estimateFromActivity(activity.take(3)), isNull); // one day isn't enough
    });

    test('round-trips through JSON', () {
      const Sleep_Schedule s = Sleep_Schedule(wake: Clock_Time(6, 30), bed: Clock_Time(22), weekendBed: Clock_Time(0, 30));
      final Sleep_Schedule? back = Sleep_Schedule.fromJson(s.toJson());
      expect(back?.wake, s.wake);
      expect(back?.weekendBed, s.weekendBed);
    });

    test('the tracker uses the user schedule without a location', () {
      final Circadian_Tracker tracker = Circadian_Tracker()..sleepSchedule = normal;
      expect(tracker.restPhase(at(30, 3)), Rest_Phase.asleep);
      expect(tracker.isUserAwake(at(30, 12)), isTrue);
      expect(Circadian_Tracker().effectiveSchedule.wake, Sleep_Schedule.fallback.wake);
      final Circadian_Tracker chicago = Circadian_Tracker(latitude: 41.8781, longitude: -87.6298);
      final Sleep_Schedule? sun = chicago.sunSchedule(DateTime(2026, 12, 21));
      expect(sun, isNotNull);
      expect(sun!.wake.minutes, inInclusiveRange(6 * 60, 9 * 60)); // around sunrise, kept to 6 - 9 AM in any time zone
    });
  });

  group('Habit', () {
    test('daily streaks count back from yesterday while today is open', () {
      final Habit h = Habit(id: 'h', name: 'Brush teeth', createdAt: at(23, 8),
          checkIns: <DateTime>[ at(27, 21), at(28, 21), at(29, 21) ]);
      expect(h.currentStreak(at(30, 10)), 3);
      h.checkIns.add(at(30, 9));
      expect(h.currentStreak(at(30, 10)), 4);
      expect(h.bestStreak(at(30, 10)), 4);
    });

    test('days a habit is not due on do not break the streak', () {
      final Habit h = Habit(id: 'h', name: 'Standup', days: <int>{ 1, 2, 3, 4, 5 }, createdAt: at(16, 8),
          checkIns: <DateTime>[ at(16, 9), at(17, 9), at(18, 9), at(26, 9), at(27, 9) ]);
      expect(h.isDueOn(at(29, 9)), isFalse); // Sunday
      expect(h.currentStreak(at(30, 8)), 2); // Thursday + Friday
      expect(h.bestStreak(at(30, 8)), 3);
      expect(h.completionRate(days: 30, now: at(30, 8)), closeTo(5 / 10, 0.001)); // 10 weekdays from the 16th to the 27th
    });

    test('a target of two check-ins a day', () {
      final Habit h = Habit(id: 'h', name: 'Brush teeth', targetPerDay: 2, createdAt: at(29, 8), checkIns: <DateTime>[ at(30, 8) ]);
      expect(h.isDoneOn(monday), isFalse);
      h.checkIns.add(at(30, 21));
      expect(h.isDoneOn(monday), isTrue);
    });

    test('round-trips through JSON', () {
      final Habit h = Habit(id: 'h', name: 'Read', category: Habit_Category.study, days: <int>{ 1, 3 },
          remindAt: const Clock_Time(20), coach: 'ghost', proofConcept: 'study', checkIns: <DateTime>[ at(30, 20) ]);
      final Habit back = Habit.fromJson(h.toJson());
      expect(back.name, 'Read');
      expect(back.days, <int>{ 1, 3 });
      expect(back.remindAt, const Clock_Time(20));
      expect(back.coach, 'ghost');
      expect(back.checkIns.single, at(30, 20));
    });
  });

  group('Intent_Parser', () {
    test('reminders with times and days', () {
      final Reminder_Intent? nightly = Intent_Parser.parseReminder('Remind me to brush my teeth every night', now: at(30, 10));
      expect(nightly?.task, 'brush my teeth');
      expect(nightly?.time, const Clock_Time(20));
      expect(nightly?.isDaily, isTrue);

      final Reminder_Intent? weekdays = Intent_Parser.parseReminder('remind me to stretch every weekday at 3pm');
      expect(weekdays?.task, 'stretch');
      expect(weekdays?.time, const Clock_Time(15));
      expect(weekdays?.days, <int>{ 1, 2, 3, 4, 5 });

      final Reminder_Intent? tomorrow = Intent_Parser.parseReminder('remind me tomorrow at 8 to call mom', now: at(30, 10));
      expect(tomorrow?.task, 'call mom');
      expect(tomorrow?.time, const Clock_Time(8));
      expect(tomorrow?.isRepeating, isFalse);
      expect(tomorrow?.nextOccurrence(at(30, 10)), DateTime(2026, 12, 1, 8));

      final Reminder_Intent? trash = Intent_Parser.parseReminder('Remind me at 5 to take out the trash on mondays');
      expect(trash?.task, 'take out the trash');
      expect(trash?.time, const Clock_Time(17)); // "at 5" means 5 PM
      expect(trash?.days, <int>{ 1 });

      final Reminder_Intent? dentist = Intent_Parser.parseReminder('remind me about the dentist on friday at 2:30pm', now: at(30, 10));
      expect(dentist?.task, 'the dentist');
      expect(dentist?.isRepeating, isFalse);
      expect(dentist?.date, DateTime(2026, 12, 4)); // the coming Friday
      expect(dentist?.nextOccurrence(at(30, 10)), DateTime(2026, 12, 4, 14, 30));

      expect(Intent_Parser.parseReminder('remind me'), isNull);
      expect(Intent_Parser.parseReminder('hello there'), isNull);
    });

    test('a one-off without a day fires at the next occurrence', () {
      final Reminder_Intent? r = Intent_Parser.parseReminder('remind me to water the plants at 9am', now: at(30, 10));
      expect(r?.nextOccurrence(at(30, 10)), DateTime(2026, 12, 1, 9));
    });

    test('notes, recall, quizzes and news', () {
      expect(Intent_Parser.parseNote('note: buy milk'), 'buy milk');
      expect(Intent_Parser.parseNote("Remember that Sam's birthday is May 3"), "Sam's birthday is May 3");
      expect(Intent_Parser.parseNote('jot down call the bank'), 'call the bank');
      expect(Intent_Parser.parseNote('my notebook is great'), isNull);
      expect(Intent_Parser.parseNote('do you remember that day?'), isNull);

      expect(Intent_Parser.parseRecall('What did I note about the dentist?'), 'the dentist');
      expect(Intent_Parser.parseQuizTopic('Quiz me on the French Revolution!'), 'the French Revolution');
      expect(Intent_Parser.parseQuizTopic('quiz me'), '');
      expect(Intent_Parser.parseNewsTopic('any news about space?'), 'space');
      expect(Intent_Parser.parseNewsTopic('catch me up'), '');
      expect(Intent_Parser.parseNewsTopic('good news, I passed!'), isNull);
    });
  });

  group('Safety_Screen', () {
    test('flags crisis language', () {
      expect(Safety_Screen.check('I want to die').isCrisis, isTrue);
      expect(Safety_Screen.check('I’m going to hurt myself').isCrisis, isTrue);
      expect(Safety_Screen.check("I don't want to wake up tomorrow").isCrisis, isTrue);
      expect(Safety_Screen.check('feeling suicidal').isCrisis, isTrue);
    });

    test('flags distress without crying wolf', () {
      expect(Safety_Screen.check('I feel so hopeless lately').isConcern, isTrue);
      expect(Safety_Screen.check('This homework is killing me').isSafe, isTrue);
      expect(Safety_Screen.check("I'm killing it at work").isSafe, isTrue);
      expect(Safety_Screen.check('Good news, I passed!').isSafe, isTrue);
    });

    test('crisis resources', () {
      expect(Safety_Screen.crisisLine(countryCode: 'us'), contains('988'));
      expect(Safety_Screen.crisisLine(countryCode: 'GB'), contains('116 123'));
      expect(Safety_Screen.crisisLine(), contains('findahelpline.com'));
      expect(Safety_Screen.crisisMessage(name: 'Ana'), contains('Ana'));
    });
  });

  test('Text_Search ranks by shared words', () {
    expect(Text_Search.score('dentist appointment', 'Dentist appointment on Friday'), greaterThan(0.9));
    expect(Text_Search.score('dentist', 'Grocery list'), 0.0);
    expect(Text_Search.tokens('Running to the stores'), <String>['runn', 'store']);
    final List<String> ranked = Text_Search.rank<String>('french homework', <String>['math homework', 'French homework due Friday', 'groceries'], (s) => s);
    expect(ranked.first, 'French homework due Friday');
  });

  group('Web_Search_Service feeds', () {
    test('parses RSS', () {
      const String rss = '''<?xml version="1.0"?><rss><channel><title>Feed</title>
        <item><title><![CDATA[Rocket lands &amp; returns]]></title><link>https://example.com/a</link>
          <description>&lt;p&gt;It worked.&lt;/p&gt;</description><pubDate>Mon, 30 Nov 2026 14:05:00 GMT</pubDate></item>
        <item><title>Second</title><link>https://example.com/b</link></item>
      </channel></rss>''';
      final List<Web_Result> items = Web_Search_Service.parseFeed(rss, source: 'Test');
      expect(items.length, 2);
      expect(items.first.title, 'Rocket lands & returns');
      expect(items.first.snippet, 'It worked.');
      expect(items.first.url, 'https://example.com/a');
      expect(items.first.published?.toUtc(), DateTime.utc(2026, 11, 30, 14, 5));
      expect(items.first.source, 'Test');
      expect(items.first.kind, Web_Result_Kind.news);
    });

    test('parses Atom', () {
      const String atom = '''<feed xmlns="http://www.w3.org/2005/Atom">
        <entry><title>Atom story</title><link href="https://example.com/atom"/><summary>Short</summary><updated>2026-11-30T10:00:00Z</updated></entry>
      </feed>''';
      final Web_Result item = Web_Search_Service.parseFeed(atom).single;
      expect(item.url, 'https://example.com/atom');
      expect(item.published?.toUtc(), DateTime.utc(2026, 11, 30, 10));
    });

    test('reads RFC-822 dates with offsets', () {
      expect(Web_Search_Service.parseDate('Tue, 01 Dec 2026 09:00:00 -0500')?.toUtc(), DateTime.utc(2026, 12, 1, 14));
      expect(Web_Search_Service.parseDate('not a date'), isNull);
    });
  });

  test('Object_Spotter scores concepts from labels, captions and faces', () {
    final Object_Spotter spotter = Object_Spotter();
    final Map<String, double> toothbrush = spotter.matchConcepts(const Image_Analysis(labels: <Vision_Label>[ Vision_Label('Toothbrush', 0.8) ]));
    expect(toothbrush['toothbrush'], closeTo(0.8, 0.001));

    final Map<String, double> salad = spotter.matchConcepts(const Image_Analysis(), caption: 'A bowl of fresh salad on a table.');
    expect(salad['healthy_food'], closeTo(0.75, 0.001));
    expect(salad.containsKey('treat'), isFalse);

    final Map<String, double> selfie = spotter.matchConcepts(const Image_Analysis(faces: <Vision_Face>[ Vision_Face(Rect.fromLTWH(0, 0, 10, 10), smiling: 0.9) ]));
    expect(selfie.keys.first, 'smile');
    expect(selfie['person'], closeTo(0.8, 0.001));
    expect(spotter.forCategory('hygiene').map((c) => c.name), contains('toothbrush'));
  });

  group('Stores', () {
    late Directory temp;
    late File_Storage storage;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('companion_backend_test');
      storage = File_Storage(folderName: 'data', directoryProvider: () async => temp);
    });

    tearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    test('Preference_Store keeps typed values across loads', () async {
      final Preference_Store prefs = Preference_Store(storage);
      await prefs.load();
      await prefs.set('name', 'Ana');
      await prefs.setClock('wake', const Clock_Time(6, 45));
      expect(await prefs.addToList('topics', 'Space'), isTrue);
      expect(await prefs.addToList('topics', 'space'), isFalse); // no duplicates
      await prefs.setAll(<String, Object?>{ 'level': 2, 'name': null });

      final Preference_Store again = Preference_Store(storage);
      await again.load();
      expect(again.getString('name', 'none'), 'none');
      expect(again.getClock('wake'), const Clock_Time(6, 45));
      expect(again.getStringList('topics'), <String>['Space']);
      expect(again.getInt('level'), 2);
      expect(again.getBool('missing', true), isTrue);
    });

    test('Memory_Store replaces keyed facts and recalls by keyword', () async {
      final Memory_Store mem = Memory_Store(storage);
      await mem.load();
      await mem.remember('Works as a nurse', key: 'occupation', category: 'identity');
      await mem.remember('Works night shifts as a nurse', key: 'occupation', category: 'identity');
      await mem.remember('Has a dog named Biscuit', category: 'people');
      await mem.remember('has a dog named biscuit', category: 'people'); // duplicate text
      expect(mem.facts.length, 2);
      expect(mem.byKey('occupation')?.text, 'Works night shifts as a nurse');
      expect(mem.recall('what is my dog called?').first.text, 'Has a dog named Biscuit');
      expect(mem.summary(), contains('night shifts'));

      final Memory_Store again = Memory_Store(storage);
      await again.load();
      expect(again.facts.length, 2);
    });

    test('Notes_Store tags, searches, pins and averages moods', () async {
      final Notes_Store store = Notes_Store(storage);
      await store.load();
      final Note wifi = await store.add('The wifi password is on the router #home');
      await store.add('French homework due Friday #school', kind: Note_Kind.study);
      await store.add('Felt okay today', kind: Note_Kind.mood, mood: 3);
      await store.add('Great run this morning', kind: Note_Kind.mood, mood: 5);

      expect(wifi.tags, <String>['home']);
      expect(store.search('#school').single.text, contains('French'));
      expect(store.search('wifi password').first.id, wifi.id);
      expect(store.averageMood(), 4.0);
      expect(store.allTags, containsAll(<String>['home', 'school']));

      final Note last = store.notes.last;
      await store.togglePin(last);
      expect(store.notes.first.id, last.id); // pinned first
    });

    test('Habit_Tracker checks in and tracks today', () async {
      final Habit_Tracker tracker = Habit_Tracker(storage);
      await tracker.load();
      final Habit brush = await tracker.add('Brush teeth', category: Habit_Category.hygiene, targetPerDay: 2);
      final Habit_Check_In first = await tracker.checkIn(brush);
      expect(first.completedToday, isFalse);
      final Habit_Check_In second = await tracker.checkIn(brush);
      expect(second.completedToday, isTrue);
      expect(second.streak, 1);
      expect(tracker.progressOn(), (done: 1, due: 1));

      final Habit once = await tracker.addReminder('Call the bank', DateTime.now().add(const Duration(hours: 2)));
      expect(tracker.pendingOn().map((h) => h.id), contains(once.id));
      await tracker.checkIn(once);
      expect(once.isArchived, isTrue);

      final Habit_Tracker again = Habit_Tracker(storage);
      await again.load();
      expect(again.byId(brush.id)?.countOn(DateTime.now()), 2);
    });
  });
}
