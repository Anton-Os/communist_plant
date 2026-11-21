import 'dart:async';
import 'dart:typed_data';

import 'package:communist_plant/services/text/chat.dart';

/// Routes a conversation through several [Chat_Backend]s in order, falling back to the next one when a backend
/// is unavailable, fails, times out or returns nothing. For example `[ollama, firebase, gemma, smartReply]`:
/// a home server first, the cloud when it's unreachable, on-device when offline, canned replies as a last resort.
///
/// Messages with images skip backends that can't see them. [lastBackend] tells which one answered.
class Dialogue_Service extends Chat_Backend {
  Dialogue_Service(List<Chat_Backend> backends, { this.timeout = const Duration(seconds: 45) })
    : backends = List<Chat_Backend>.of(backends);

  /// Tried in this order. Safe to edit at any time.
  final List<Chat_Backend> backends;
  /// How long each backend gets (for streams: the longest gap between chunks).
  Duration timeout;
  /// The backend that gave the most recent answer.
  Chat_Backend? lastBackend;

  @override
  String get name => 'dialogue(${backends.map((b) => b.name).join(' > ')})';

  @override
  bool get isReady => backends.any((b) => b.isReady);

  /// True as soon as any backend is ready; false once all of them have finished setting up without success.
  @override
  Future<bool> get ready {
    if (backends.isEmpty) return Future<bool>.value(false);
    final Completer<bool> result = Completer<bool>();
    int pending = backends.length;
    for (final Chat_Backend backend in backends) {
      backend.ready.then((bool ok) {
        if (ok && !result.isCompleted) result.complete(true);
      }).catchError((Object _) {}).whenComplete(() {
        pending--;
        if (pending == 0 && !result.isCompleted) result.complete(false);
      });
    }
    return result.future;
  }

  @override
  bool get supportsImages => backends.any((b) => b.supportsImages);

  @override
  Future<String?> reply(List<Chat_Message> history, { String? system }) async {
    for (final Chat_Backend backend in _candidates(history)) {
      try {
        final String? text = await backend.reply(history, system: system).timeout(timeout);
        if (text != null && text.trim().isNotEmpty) {
          lastBackend = backend;
          return text.trim();
        }
      } catch (e) {
        print('Dialogue_Service: ${backend.name} failed, trying the next backend: $e');
      }
    }
    return null;
  }

  /// Streams from the first backend that produces anything. Once a backend has started answering,
  /// a failure ends the stream instead of restarting the answer with another backend.
  @override
  Stream<String> replyStream(List<Chat_Message> history, { String? system }) async* {
    for (final Chat_Backend backend in _candidates(history)) {
      bool started = false;
      try {
        await for (final String chunk in backend.replyStream(history, system: system).timeout(timeout)) {
          if (chunk.isEmpty) continue;
          started = true;
          lastBackend = backend;
          yield chunk;
        }
        if (started) return;
      } catch (e) {
        print('Dialogue_Service: ${backend.name} failed while streaming: $e');
        if (started) return;
      }
    }
  }

  Iterable<Chat_Backend> _candidates(List<Chat_Message> history) {
    final bool needsVision = history.any((m) => m.hasImages);
    return List<Chat_Backend>.of(backends).where((b) => !needsVision || b.supportsImages);
  }

  @override
  Future<void> dispose() async {
    for (final Chat_Backend backend in backends) await backend.dispose();
  }
}

/// A conversation with memory: keeps the history and a system prompt, and sends the recent part of the
/// history with each new message. Works with any [Chat_Backend], including a [Dialogue_Service].
///
/// Images are sent with the message they belong to, then dropped from the stored history to keep later requests small.
class Dialogue {
  Dialogue(this.backend, { this.system, this.maxMessages = 40, List<Chat_Message>? history })
    : history = history ?? <Chat_Message>[];

  Chat_Backend backend;
  /// System prompt (persona, rules), sent with every request.
  String? system;
  /// How many past messages are sent along with a new one (older ones are kept in [history] but not sent).
  int maxMessages;
  final List<Chat_Message> history;

  /// Sends [text] and returns the answer (null when no backend answered; the message stays in the history either way).
  Future<String?> say(String text, { List<Uint8List> images = const <Uint8List>[] }) async {
    final Chat_Message message = Chat_Message.user(text, images: images);
    final String? answer = await backend.reply(<Chat_Message>[ ...recent, message ], system: system);
    history.add(message.withoutImages);
    if (answer != null) history.add(Chat_Message.assistant(answer));
    return answer;
  }

  /// Like [say], streaming the answer. The full answer is added to the history when the stream ends.
  Stream<String> sayStream(String text, { List<Uint8List> images = const <Uint8List>[] }) async* {
    final Chat_Message message = Chat_Message.user(text, images: images);
    final List<Chat_Message> request = <Chat_Message>[ ...recent, message ];
    history.add(message.withoutImages);
    final StringBuffer answer = StringBuffer();
    try {
      await for (final String chunk in backend.replyStream(request, system: system)) {
        answer.write(chunk);
        yield chunk;
      }
    } finally {
      if (answer.isNotEmpty) history.add(Chat_Message.assistant(answer.toString().trim()));
    }
  }

  /// Records a line said by someone else (or written ahead of time) without asking the backend.
  void add(Chat_Message message) => history.add(message.withoutImages);

  /// The part of the history sent with the next message: the last [maxMessages], starting with a user message
  /// (some backends reject a conversation that opens with the assistant).
  List<Chat_Message> get recent {
    int start = (history.length > maxMessages) ? history.length - maxMessages : 0;
    while (start < history.length && history[start].role == Chat_Role.assistant) start++;
    return history.sublist(start);
  }

  void clear() => history.clear();

  /// For saving with File_Storage.writeJson.
  Map<String, dynamic> toJson() => <String, dynamic>{
    'system': system,
    'history': history.map((m) => m.toJson()).toList(),
  };

  /// Restores a conversation saved with [toJson].
  factory Dialogue.fromJson(Chat_Backend backend, Map<String, dynamic> json, { int maxMessages = 40 }) => Dialogue(
    backend,
    system: json['system'] as String?,
    maxMessages: maxMessages,
    history: ((json['history'] as List?) ?? const <dynamic>[])
        .whereType<Map>()
        .map((m) => Chat_Message.fromJson(Map<String, dynamic>.from(m)))
        .toList(),
  );
}
