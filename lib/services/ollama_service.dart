import 'dart:async';
import 'dart:convert';

import 'package:ollama_dart/ollama_dart.dart';

import 'package:communist_plant/services/text/chat.dart';

/// Chat with models served by Ollama (https://ollama.com), on this device or another machine on the network.
///
/// The server is checked at startup and again (at most every [reconnectInterval]) when it was unreachable,
/// so it can be started after the app. Vision models (llava, gemma3, qwen2.5vl, llama3.2-vision...) accept images.
class Ollama_Service extends Chat_Backend {
  Ollama_Service({
    this.modelName = 'qwen3',
    String baseUrl = 'http://10.0.0.92:11434',
    this.timeout = const Duration(seconds: 60),
    this.think,
    this.options,
    bool? vision,
    this.reconnectInterval = const Duration(seconds: 30),
  }) : urlPath = baseUrl, _vision = vision {
    client = OllamaClient(config: OllamaConfig(baseUrl: baseUrl, timeout: timeout));
    _initFuture = _check(); // checks the server, lists the models
  }

  /// Checks that the server answers and lists its models. Returns true when it's reachable.
  Future<bool> init() async {
    _lastCheck = DateTime.now();
    try {
      final VersionResponse version = await client.version.get().timeout(_checkTimeout);
      print('Ollama_Service: connected to Ollama ${version.version} at $urlPath');
      _isReady = true;
    } catch (e) {
      print('Ollama_Service: server at $urlPath is unreachable: $e');
      _isReady = false;
      return false;
    }

    try { // informational only: the server is reachable either way
      final List<String> names = await listModels();
      print('Ollama_Service: selected model $modelName\nAvailable models:');
      for (final String name in names) print('  - $name');
      if (names.isNotEmpty && !names.any((n) => n == modelName || n == '$modelName:latest' || n.split(':').first == modelName)) {
        print('Ollama_Service: "$modelName" is not installed on the server (run `ollama pull $modelName`)');
      }
    } catch (e) {
      print('Ollama_Service: could not list models: $e');
    }
    return true;
  }

  @override
  Future<bool> get ready => _initFuture;

  /// Model names installed on the server.
  Future<List<String>> listModels() async {
    final ListResponse list = await client.models.list();
    return <String>[ for (final ModelSummary m in list.models ?? <ModelSummary>[]) if (m.name != null) m.name! ];
  }

  // ------------ Chat ------------ //

  @override
  Future<String?> reply(List<Chat_Message> history, { String? system }) async {
    if (!await _ensureConnected()) return null;
    try {
      final ChatResponse response = await client.chat.create(request: _request(history, system));
      final String text = Chat_Backend.stripThinking(response.message?.content ?? '');
      return text.isEmpty ? null : text;
    } catch (e) {
      print('Ollama_Service: chat failed: $e');
      _isReady = false; // re-check the server before the next request
      return null;
    }
  }

  @override
  Stream<String> replyStream(List<Chat_Message> history, { String? system }) async* {
    if (!await _ensureConnected()) return;
    final Thinking_Filter filter = Thinking_Filter();
    try {
      await for (final ChatStreamEvent event in client.chat.createStream(request: _request(history, system))) {
        final String visible = filter.add(event.message?.content ?? '');
        if (visible.isNotEmpty) yield visible;
      }
      final String rest = filter.flush();
      if (rest.isNotEmpty) yield rest;
    } catch (e) {
      print('Ollama_Service: streaming failed: $e');
      _isReady = false;
      rethrow; // lets Dialogue_Service move on when nothing was said yet
    }
  }

  /// Sends raw Ollama messages (kept for code written against the earlier API).
  Future<String?> getResponse(List<ChatMessage> messages) async {
    if (!await _ensureConnected()) return null;
    final ChatResponse response = await client.chat.create(request: ChatRequest(model: modelName, messages: messages, think: _thinkValue, options: options));
    return Chat_Backend.stripThinking(response.message?.content ?? '');
  }

  ChatRequest _request(List<Chat_Message> history, String? system) => ChatRequest(
    model: modelName,
    messages: toOllamaMessages(history, system: system),
    think: _thinkValue,
    options: options,
  );

  /// Converts shared chat messages to Ollama's format (images are sent base64-encoded).
  static List<ChatMessage> toOllamaMessages(List<Chat_Message> history, { String? system }) => <ChatMessage>[
    if (system != null && system.trim().isNotEmpty) ChatMessage.system(system),
    for (final Chat_Message m in history)
      (switch (m.role) {
        Chat_Role.system => ChatMessage.system(m.text),
        Chat_Role.user => ChatMessage.user(m.text, images: m.hasImages ? m.images.map(base64Encode).toList() : null),
        Chat_Role.assistant => ChatMessage.assistant(m.text),
      }),
  ];

  // ------------ Connection ------------ //

  /// True when the server is (or just became) reachable. Re-checks at most every [reconnectInterval].
  Future<bool> _ensureConnected() async {
    if (_isReady) return true;
    if (_checking != null) return _checking!;
    final DateTime? last = _lastCheck;
    if (last != null && DateTime.now().difference(last) < reconnectInterval) return false;
    return _check();
  }

  /// Runs [init] unless a check is already in flight (then joins it).
  Future<bool> _check() => _checking ??= init().whenComplete(() { _checking = null; });

  @override
  bool get isReady => _isReady;

  @override
  String get name => 'ollama:$modelName';

  @override
  bool get supportsImages => _vision ?? looksLikeVisionModel(modelName);

  /// Guesses from the model name whether it accepts images.
  static bool looksLikeVisionModel(String model) {
    final String m = model.toLowerCase();
    return const <String>['llava', 'vision', 'gemma3', 'gemma4', 'qwen2.5vl', 'qwen2.5-vl', 'qwen3-vl', 'qwen3vl', 'moondream', 'minicpm-v', 'mistral-small3', 'llama4']
        .any(m.contains);
  }

  ThinkValue? get _thinkValue => (think == null) ? null : ThinkValue.enabled(think!);

  @override
  Future<void> dispose() async { client.close(); }

  /// Model used for chat; can be changed at any time.
  String modelName;
  final String urlPath;
  final Duration timeout;
  /// For reasoning models (qwen3, deepseek-r1...): false answers faster without thinking first, null uses the model default.
  bool? think;
  /// Sampling options (temperature, numPredict...), null for the model's defaults.
  ModelOptions? options;
  Duration reconnectInterval;
  late final OllamaClient client;

  final bool? _vision;
  late final Future<bool> _initFuture;
  Future<bool>? _checking;
  DateTime? _lastCheck;
  bool _isReady = false;
  static const Duration _checkTimeout = Duration(seconds: 5);
}
