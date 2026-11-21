import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

/// Who said a [Chat_Message].
enum Chat_Role { system, user, assistant }

/// One message of a conversation, shared by every chat backend in this package
/// (Ollama, Firebase AI, Gemma, ML Kit Smart Reply), so callers can switch backends without changing code.
class Chat_Message {
  const Chat_Message(this.role, this.text, { this.images = const <Uint8List>[] });
  const Chat_Message.system(String text) : this(Chat_Role.system, text);
  const Chat_Message.user(String text, { List<Uint8List> images = const <Uint8List>[] }) : this(Chat_Role.user, text, images: images);
  const Chat_Message.assistant(String text) : this(Chat_Role.assistant, text);

  final Chat_Role role;
  final String text;
  /// Encoded images (JPEG, PNG, WebP...) sent with the text to backends that can see ([Chat_Backend.supportsImages]).
  final List<Uint8List> images;

  bool get isUser => role == Chat_Role.user;
  bool get hasImages => images.isNotEmpty;

  /// The same message without its images (used to keep long histories light).
  Chat_Message get withoutImages => hasImages ? Chat_Message(role, text) : this;

  /// JSON for storage (for example with File_Storage). Images are not stored.
  Map<String, dynamic> toJson() => <String, dynamic>{ 'role': role.name, 'text': text };

  factory Chat_Message.fromJson(Map<String, dynamic> json) {
    final String roleName = json['role'] as String? ?? Chat_Role.user.name;
    final Chat_Role role = Chat_Role.values.firstWhere((r) => r.name == roleName, orElse: () => Chat_Role.user);
    return Chat_Message(role, json['text'] as String? ?? '');
  }

  @override
  String toString() => '${role.name}: $text${hasImages ? ' [${images.length} image(s)]' : ''}';
}

/// Something that can hold a conversation: a local or remote language model, or a canned-reply engine.
///
/// Implementations only need [name], [isReady], [ready] and [reply]. Everything else has a default built on [reply]:
/// override [replyStream] for real token streaming, and [supportsImages] when the backend can look at pictures.
abstract class Chat_Backend {
  /// Short name used in logs, e.g. "ollama:qwen3".
  String get name;

  /// True when the backend can answer right now.
  bool get isReady;

  /// Completes once setup has finished (true when ready). Setup failures complete with false rather than throwing.
  Future<bool> get ready;

  /// True when user messages may carry [Chat_Message.images].
  bool get supportsImages => false;

  /// Answers the last message of [history]. [system] is the system prompt (persona, rules...).
  /// Returns null when there's no answer (not ready, failed, filtered or empty). Implementations shouldn't throw.
  Future<String?> reply(List<Chat_Message> history, { String? system });

  /// Streams the answer as it's generated. The default emits the whole [reply] at once.
  Stream<String> replyStream(List<Chat_Message> history, { String? system }) async* {
    final String? text = await reply(history, system: system);
    if (text != null && text.isNotEmpty) yield text;
  }

  /// One-off prompt with no history.
  Future<String?> promptToTxt(String prompt, { String? system, List<Uint8List> images = const <Uint8List>[] }) =>
      reply(<Chat_Message>[ Chat_Message.user(prompt, images: images) ], system: system);

  /// Describes an encoded image. Returns null when this backend can't see images.
  Future<String?> describeImage(Uint8List image, { String prompt = 'Describe what is in this picture in one or two sentences.', String? system }) async {
    if (!supportsImages) return null;
    return promptToTxt(prompt, system: system, images: <Uint8List>[ image ]);
  }

  /// Asks for a numbered list of [itemTxt] (e.g. "party games") given [prompt] and returns the items.
  Future<List<String>> promptToItemList(String itemTxt, String prompt, { int maxItems = 20, String? system }) async {
    final String? text = await promptToTxt('Create a numbered list of $itemTxt given the following:\n$prompt', system: system);
    if (text == null) return <String>[];
    final List<String> items = parseList(text);
    return (items.length > maxItems) ? items.sublist(0, maxItems) : items;
  }

  /// Frees resources. Safe to call more than once.
  Future<void> dispose() async {}

  // ------------ Text Helpers ------------ //

  static final RegExp _thinkBlock = RegExp(r'<think>[\s\S]*?(?:</think>|$)', caseSensitive: false);

  /// Removes the `<think>...</think>` reasoning that models like qwen3 and deepseek-r1 put before their answer.
  static String stripThinking(String text) {
    String out = text;
    final String lower = out.toLowerCase();
    final int close = lower.lastIndexOf('</think>');
    if (close != -1 && !lower.contains('<think>')) out = out.substring(close + '</think>'.length); // opening tag was in the prompt
    return out.replaceAll(_thinkBlock, '').trim();
  }

  static final RegExp _listItem = RegExp(r'^\s*(?:\d{1,3}\s*[.):\]-]|[-*•])\s+(.+)$');

  /// Pulls the items out of a numbered or bulleted list ("1. ...", "2) ...", "- ...", "* ...").
  /// Markdown emphasis is removed. Lines that aren't list items are skipped.
  static List<String> parseList(String text) {
    final List<String> items = <String>[];
    for (final String line in text.split(RegExp(r'\r?\n'))) {
      final Match? match = _listItem.firstMatch(line);
      if (match == null) continue;
      final String item = match.group(1)!.replaceAll(RegExp(r'\*\*|__|`'), '').trim();
      if (item.isNotEmpty) items.add(item);
    }
    return items;
  }
}

/// Removes `<think>` blocks from streamed text, chunk by chunk.
/// Feed each chunk to [add] and pass on what it returns; call [flush] when the stream ends.
class Thinking_Filter {
  final StringBuffer _raw = StringBuffer();
  int _emitted = 0;

  String add(String chunk) {
    _raw.write(chunk);
    String visible = _visible(_raw.toString());
    // hold back what might be the start of a "<think>" tag until the next chunk shows what it is
    for (int n = math.min(6, visible.length); n > 0; n--) {
      if ('<think>'.startsWith(visible.substring(visible.length - n).toLowerCase())) {
        visible = visible.substring(0, visible.length - n);
        break;
      }
    }
    return _delta(visible);
  }

  String flush() => _delta(_visible(_raw.toString()));

  String _delta(String visible) {
    if (visible.length <= _emitted) return '';
    final String delta = visible.substring(_emitted);
    _emitted = visible.length;
    return delta;
  }

  static String _visible(String raw) {
    final String withoutBlocks = raw.replaceAll(Chat_Backend._thinkBlock, '');
    return withoutBlocks.trimLeft();
  }
}
