import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:google_mlkit_smart_reply/google_mlkit_smart_reply.dart';

import 'package:communist_plant/services/text/chat.dart';

/// Short canned replies ("Sounds good!", "Sure, what time?") from ML Kit Smart Reply. On-device, offline, instant,
/// English only. Too simple for real conversation, but a good last fallback in a Dialogue_Service, or for
/// suggesting quick answers to the user. Android and iOS only.
class Smart_Reply_Service extends Chat_Backend {
  Smart_Reply_Service({ this.pickLongest = true });

  static bool get isSupported => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  /// Up to three suggested answers to the last user message (empty when ML Kit has none).
  Future<List<String>> suggestions(List<Chat_Message> history) async {
    if (!isSupported) return const <String>[];
    final SmartReply smartReply = SmartReply();
    try {
      // Smart Reply suggests what the *local* user could say next, so the assistant is "local" and the user is "remote".
      final List<Chat_Message> lines = history.where((m) => m.role != Chat_Role.system && m.text.trim().isNotEmpty).toList();
      if (lines.isEmpty || lines.last.role != Chat_Role.user) return const <String>[];
      int timestamp = DateTime.now().millisecondsSinceEpoch - lines.length * 60000;
      for (final Chat_Message m in lines) {
        timestamp += 60000;
        if (m.role == Chat_Role.user) smartReply.addMessageToConversationFromRemoteUser(m.text, timestamp, 'user');
        else smartReply.addMessageToConversationFromLocalUser(m.text, timestamp);
      }
      final SmartReplySuggestionResult result = await smartReply.suggestReplies();
      return (result.status == SmartReplySuggestionResultStatus.success) ? List<String>.of(result.suggestions) : const <String>[];
    } catch (e) {
      print('Smart_Reply_Service: $e');
      return const <String>[];
    } finally {
      try { await smartReply.close(); } catch (_) {}
    }
  }

  /// The longest suggestion (or the first, when [pickLongest] is false). Smart Reply has no system prompt, so [system] is ignored.
  @override
  Future<String?> reply(List<Chat_Message> history, { String? system }) async {
    final List<String> options = await suggestions(history);
    if (options.isEmpty) return null;
    if (!pickLongest) return options.first;
    return options.reduce((a, b) => (b.length > a.length) ? b : a);
  }

  @override
  String get name => 'smart_reply';

  @override
  bool get isReady => isSupported;

  @override
  Future<bool> get ready async => isSupported;

  bool pickLongest;
}
