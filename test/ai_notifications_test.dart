import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import 'package:communist_plant/services/text/chat.dart';
import 'package:communist_plant/services/text/dialogue.dart';
import 'package:communist_plant/services/vision/image_input.dart';
import 'package:communist_plant/services/notification_service.dart';
import 'package:communist_plant/services/ollama_service.dart';
import 'package:communist_plant/services/firebase_ai_service.dart';

/// A scripted backend for testing routing.
class Fake_Backend extends Chat_Backend {
  Fake_Backend(this.name, { this.answer, this.error, this.delay = Duration.zero, this.vision = false, this.chunks });
  @override
  final String name;
  final String? answer;
  final Object? error;
  final Duration delay;
  final bool vision;
  final List<String>? chunks;
  final List<List<Chat_Message>> calls = <List<Chat_Message>>[];

  @override
  bool get isReady => true;
  @override
  Future<bool> get ready async => true;
  @override
  bool get supportsImages => vision;

  @override
  Future<String?> reply(List<Chat_Message> history, { String? system }) async {
    calls.add(history);
    await Future<void>.delayed(delay);
    if (error != null) throw error!;
    return answer;
  }

  @override
  Stream<String> replyStream(List<Chat_Message> history, { String? system }) async* {
    calls.add(history);
    if (error != null) throw error!;
    for (final String c in chunks ?? <String>[ if (answer != null) answer! ]) yield c;
  }
}

void main() {
  group('Chat helpers', () {
    test('strips reasoning blocks', () {
      expect(Chat_Backend.stripThinking('<think>\nhmm, the user...\n</think>\n\nHello there!'), 'Hello there!');
      expect(Chat_Backend.stripThinking('reasoning without an opening tag</think>Hi!'), 'Hi!');
      expect(Chat_Backend.stripThinking('<think>never finished'), '');
      expect(Chat_Backend.stripThinking('No thinking here.'), 'No thinking here.');
    });

    test('filters reasoning out of a stream, even when tags are split across chunks', () {
      final Thinking_Filter filter = Thinking_Filter();
      final String out = <String>['<thi', 'nk>secret plan', '</th', 'ink>Hel', 'lo ', 'world'].map(filter.add).join() + filter.flush();
      expect(out, 'Hello world');
    });

    test('parses numbered and bulleted lists', () {
      const String text = 'Here you go:\n1. **Tag** - run around\n2) Hide and seek\n3: Red light\n- Bonus game\nThanks!';
      expect(Chat_Backend.parseList(text), <String>['Tag - run around', 'Hide and seek', 'Red light', 'Bonus game']);
    });

    test('messages round-trip through JSON without their images', () {
      final Chat_Message m = Chat_Message.user('look', images: <Uint8List>[ Uint8List.fromList(<int>[1, 2, 3]) ]);
      final Chat_Message back = Chat_Message.fromJson(m.toJson());
      expect(back.role, Chat_Role.user);
      expect(back.text, 'look');
      expect(back.hasImages, isFalse);
    });

    test('Ollama and Gemini message conversion', () {
      final List<Chat_Message> history = <Chat_Message>[
        const Chat_Message.assistant('greeting before the user spoke'),
        const Chat_Message.user('hi'),
        const Chat_Message.assistant('hello'),
        const Chat_Message.system('extra rule'),
      ];
      expect(Ollama_Service.toOllamaMessages(history, system: 'persona').length, 5);
      // expect(Firebase_AI_Service.toContents(history).map((c) => c.role).toList(), <String?>['user', 'model']);
      expect(Ollama_Service.looksLikeVisionModel('llava:13b'), isTrue);
      expect(Ollama_Service.looksLikeVisionModel('qwen3'), isFalse);
    });
  });

  group('Dialogue_Service', () {
    final List<Chat_Message> hi = <Chat_Message>[ const Chat_Message.user('hi') ];

    test('falls back past failing, empty and slow backends', () async {
      final Fake_Backend broken = Fake_Backend('broken', error: Exception('offline'));
      final Fake_Backend empty = Fake_Backend('empty', answer: '  ');
      final Fake_Backend slow = Fake_Backend('slow', answer: 'too late', delay: const Duration(milliseconds: 300));
      final Fake_Backend good = Fake_Backend('good', answer: 'hello!');
      final Dialogue_Service router = Dialogue_Service(<Chat_Backend>[broken, empty, slow, good], timeout: const Duration(milliseconds: 100));
      expect(await router.reply(hi), 'hello!');
      expect(router.lastBackend, same(good));
    });

    test('returns null when nobody answers', () async {
      final Dialogue_Service router = Dialogue_Service(<Chat_Backend>[ Fake_Backend('a'), Fake_Backend('b', error: StateError('x')) ]);
      expect(await router.reply(hi), isNull);
    });

    test('messages with images skip backends that cannot see', () async {
      final Fake_Backend blind = Fake_Backend('blind', answer: 'what picture?');
      final Fake_Backend seeing = Fake_Backend('seeing', answer: 'a cat', vision: true);
      final Dialogue_Service router = Dialogue_Service(<Chat_Backend>[blind, seeing]);
      final String? answer = await router.promptToTxt('what is this?', images: <Uint8List>[ Uint8List(4) ]);
      expect(answer, 'a cat');
      expect(blind.calls, isEmpty);
    });

    test('streams from the first backend that says something', () async {
      final Dialogue_Service router = Dialogue_Service(<Chat_Backend>[
        Fake_Backend('broken', error: Exception('down')),
        Fake_Backend('streamer', chunks: <String>['Hel', 'lo']),
      ]);
      expect(await router.replyStream(hi).join(), 'Hello');
      expect(router.lastBackend?.name, 'streamer');
    });
  });

  group('Dialogue', () {
    test('keeps memory, sends a bounded window starting with the user', () async {
      final Fake_Backend backend = Fake_Backend('echo', answer: 'ok');
      final Dialogue dialogue = Dialogue(backend, system: 'be nice', maxMessages: 3);
      await dialogue.say('one');
      await dialogue.say('two');
      await dialogue.say('three', images: <Uint8List>[ Uint8List(2) ]);
      expect(dialogue.history.length, 6);
      expect(dialogue.history.any((m) => m.hasImages), isFalse); // images aren't stored
      final List<Chat_Message> lastRequest = backend.calls.last;
      expect(lastRequest.first.role, Chat_Role.user);
      expect(lastRequest.last.text, 'three');
      expect(lastRequest.last.hasImages, isTrue); // ...but are sent with their own message
      expect(lastRequest.length, lessThanOrEqualTo(4));
    });

    test('saves and restores', () async {
      final Dialogue dialogue = Dialogue(Fake_Backend('echo', answer: 'ok'), system: 'persona');
      await dialogue.say('hello');
      final Dialogue restored = Dialogue.fromJson(Fake_Backend('other'), dialogue.toJson());
      expect(restored.system, 'persona');
      expect(restored.history.map((m) => m.text).toList(), <String>['hello', 'ok']);
    });
  });

  group('Image_Input', () {
    test('recognizes image formats', () {
      expect(Image_Input.mimeTypeOf(Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF, 0xE0])), 'image/jpeg');
      expect(Image_Input.mimeTypeOf(Uint8List.fromList(<int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A])), 'image/png');
      expect(Image_Input.mimeTypeOf(Uint8List.fromList('RIFF\x00\x00\x00\x00WEBPVP8 '.codeUnits)), 'image/webp');
      expect(Image_Input.mimeTypeOf(Uint8List.fromList('\x00\x00\x00\x18ftypheic'.codeUnits)), 'image/heic');
      expect(Image_Input.mimeTypeOf(Uint8List.fromList('\x00\x00\x00\x18ftyp'.codeUnits)), 'image/heic'); // too short to read the brand
      expect(Image_Input.extensionFor('image/png'), 'png');
    });
  });

  group('Notification_Service time helpers', () {
    late tz.Location chicago;
    setUpAll(() { tz_data.initializeTimeZones(); chicago = tz.getLocation('America/Chicago'); });

    test('daily: later today, or tomorrow once the time has passed', () {
      final tz.TZDateTime morning = tz.TZDateTime(chicago, 2026, 11, 17, 8, 0);
      expect(Notification_Service.nextDaily(morning, 9, 30), tz.TZDateTime(chicago, 2026, 11, 17, 9, 30));
      expect(Notification_Service.nextDaily(morning, 8, 0), tz.TZDateTime(chicago, 2026, 11, 18, 8, 0)); // not "now"
    });

    test('daily across a DST change keeps the wall-clock time', () {
      final tz.TZDateTime t = Notification_Service.nextDaily(tz.TZDateTime(chicago, 2026, 3, 7, 22, 0), 9, 0);
      expect(t.hour, 9);
      expect(t.day, 8); // DST starts March 8, 2026
    });

    test('weekly lands on the right weekday', () {
      final tz.TZDateTime tuesday = tz.TZDateTime(chicago, 2026, 11, 17, 12, 0);
      final tz.TZDateTime t = Notification_Service.nextWeekly(tuesday, DateTime.monday, 7, 15);
      expect(t, tz.TZDateTime(chicago, 2026, 11, 23, 7, 15));
      expect(Notification_Service.nextWeekly(tuesday, DateTime.tuesday, 11, 0).day, 24); // already passed today
    });

    test('monthly skips months without that day and rolls over the year', () {
      expect(Notification_Service.nextMonthly(tz.TZDateTime(chicago, 2026, 1, 31, 12, 0), 31, 9, 0), tz.TZDateTime(chicago, 2026, 3, 31, 9, 0));
      expect(Notification_Service.nextMonthly(tz.TZDateTime(chicago, 2026, 12, 20, 12, 0), 5, 9, 0), tz.TZDateTime(chicago, 2027, 1, 5, 9, 0));
    });

    test('rejects impossible times', () {
      final tz.TZDateTime now = tz.TZDateTime(chicago, 2026, 11, 17);
      expect(() => Notification_Service.nextDaily(now, 24, 0), throwsRangeError);
      expect(() => Notification_Service.nextWeekly(now, 8, 9, 0), throwsRangeError);
      expect(() => Notification_Service.nextMonthly(now, 0, 9, 0), throwsRangeError);
    });
  });
}
