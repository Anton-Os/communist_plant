import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:flutter_edge_ai_litertlm/flutter_edge_ai_litertlm.dart';

import 'package:communist_plant/services/text/chat.dart';

export 'package:flutter_edge_ai/flutter_edge_ai.dart'
    show InferenceModel, ModelType, PreferredBackend;

/// On-device language model (Gemma 4 by default) through `flutter_edge_ai`, running offline once downloaded.
///
/// The model file (about 2.5 GB for Gemma 4 E2B) downloads on first use when [autoInstall] is true; watch
/// [downloadProgress] to show it. Only `.litertlm` models are supported (the LiteRT-LM engine is registered here);
/// `.task` models would also need the `flutter_edge_ai_mediapipe` package.
/// Requests run one at a time, because on-device inference is serialized on the loaded model.
class Gemma_Service extends Chat_Backend {
  Gemma_Service({
    this.modelUrl = defaultModelUrl,
    this.modelType = ModelType.gemma4,
    this.huggingFaceToken,
    this.supportImage = false,
    this.preferredBackend = PreferredBackend.gpu,
    this.maxTokens = 1024,
    this.temperature = 0.8,
    this.autoInstall = true,
  }) {
    init();
  }

  static const String defaultModelUrl =
      'https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm/resolve/main/gemma-4-E2B-it.litertlm';

  // ------------ Setup ------------ //

  /// Registers the engine, downloads the model if needed (and allowed), and loads it. Returns true when ready.
  /// Safe to call again (a retry button, for example): joins a load that's already running.
  Future<bool> init() => _loading ??= _load().whenComplete(() { _loading = null; });

  /// True while the model is downloading or loading.
  bool get isLoading => _loading != null;

  Future<void> _ensureInitialized() => _engineSetup ??= FlutterEdgeAi.initialize(
        huggingFaceToken: huggingFaceToken,
        inferenceEngines: const <InferenceEngineProvider>[ LiteRtLmEngine() ],
      ).catchError((Object e, StackTrace st) {
        _engineSetup = null;
        Error.throwWithStackTrace(e, st);
      });

  Future<bool> _load() async {
    if (_isReady) return true;
    try {
      await _ensureInitialized();

      final bool installed = await FlutterEdgeAi.isModelInstalled(modelFileName);
      if (!installed && !autoInstall) {
        print('Gemma_Service: $modelFileName is not installed, call install() to download it');
        return false;
      }
      await install(); // already installed: just makes it the active model
      model = await FlutterEdgeAi.getActiveModel(
        maxTokens: maxTokens,
        preferredBackend: preferredBackend,
        supportImage: supportImage,
      );
      _isReady = true;
      final PreferredBackend? backend = model!.activeBackend;
      print('Gemma_Service: $modelFileName loaded${backend != null ? ' (${backend.name})' : ''}');
    } catch (e) {
      print('Gemma_Service: setup failed: $e');
      _isReady = false;
    }
    return _isReady;
  }

  /// Downloads the model (skipped when already installed) and makes it the active model.
  /// Progress goes to [downloadProgress], from 0.0 to 1.0.
  Future<void> install() async {
    await _ensureInitialized();
    await FlutterEdgeAi.installModel(modelType: modelType, fileType: ModelFileType.litertlm)
        .fromNetwork(modelUrl, token: huggingFaceToken)
        .withProgress((int percent) {
          downloadProgress.value = percent / 100.0;
          if (percent % 10 == 0) print('Gemma_Service: downloading $modelFileName $percent%');
        })
        .install();
    downloadProgress.value = 1.0;
  }

  /// Completes when the current load finishes (true when ready).
  @override
  Future<bool> get ready => _loading ?? Future<bool>.value(_isReady);

  // ------------ Chat ------------ //

  @override
  Future<String?> reply(List<Chat_Message> history, { String? system }) async {
    if (!_isReady || model == null) return null;
    return _serialized(() async {
      InferenceChat? chat;
      try {
        chat = await _openChat(history, system);
        final ModelResponse response = await chat.generateChatResponse();
        if (response is! TextResponse) return null;
        final String text = Chat_Backend.stripThinking(response.token);
        return text.isEmpty ? null : text;
      } catch (e) {
        print('Gemma_Service: generation failed: $e');
        return null;
      } finally {
        try { await chat?.close(); } catch (_) {}
      }
    });
  }

  @override
  Stream<String> replyStream(List<Chat_Message> history, { String? system }) async* {
    if (!_isReady || model == null) return;
    final Completer<void> done = Completer<void>();
    final Future<void> previous = _queue;
    _queue = done.future;
    await previous;
    InferenceChat? chat;
    try {
      chat = await _openChat(history, system);
      final Thinking_Filter filter = Thinking_Filter();
      await for (final ModelResponse response in chat.generateChatResponseAsync()) {
        if (response is! TextResponse) continue;
        final String visible = filter.add(response.token);
        if (visible.isNotEmpty) yield visible;
      }
      final String rest = filter.flush();
      if (rest.isNotEmpty) yield rest;
    } catch (e) {
      print('Gemma_Service: stream generation failed: $e');
    } finally {
      try { await chat?.close(); } catch (_) {}
      done.complete();
    }
  }

  /// A fresh chat holding [history]. System messages are merged into the system instruction.
  Future<InferenceChat> _openChat(List<Chat_Message> history, String? system) async {
    final String instructions = <String>[
      if (system != null && system.trim().isNotEmpty) system.trim(),
      for (final Chat_Message m in history) if (m.role == Chat_Role.system && m.text.trim().isNotEmpty) m.text.trim(),
    ].join('\n');
    final InferenceChat chat = await model!.openChat(
      temperature: temperature,
      supportImage: supportImage,
      modelType: modelType,
      systemInstruction: instructions.isEmpty ? null : instructions,
    );
    for (final Chat_Message m in history) {
      if (m.role == Chat_Role.system) continue;
      final bool isUser = m.role == Chat_Role.user;
      final Message message = (supportImage && m.hasImages)
          ? Message.withImages(text: m.text, imageBytes: List<Uint8List>.of(m.images), isUser: isUser)
          : Message.text(text: m.text, isUser: isUser);
      await chat.addQueryChunk(message);
    }
    return chat;
  }

  /// Runs [task] after every earlier request has finished.
  Future<T> _serialized<T>(Future<T> Function() task) async {
    final Completer<void> done = Completer<void>();
    final Future<void> previous = _queue;
    _queue = done.future;
    await previous;
    try { return await task(); } finally { done.complete(); }
  }

  // ------------ State ------------ //

  @override
  String get name => 'gemma:$modelFileName';

  @override
  bool get isReady => _isReady;

  @override
  bool get supportsImages => supportImage;

  /// The backend the runtime actually loaded on (reflects GPU -> CPU fallback), or null before load.
  PreferredBackend? get activeBackend => model?.activeBackend;

  /// The file name flutter_edge_ai stores the model under.
  String get modelFileName => Uri.parse(modelUrl).pathSegments.last;

  @override
  Future<void> dispose() async {
    _isReady = false;
    final InferenceModel? active = model;
    model = null;
    await active?.close();
  }

  final String modelUrl;
  final ModelType modelType;
  /// Needed only for gated Hugging Face models. Pass it from secure config, not a constant in source code.
  final String? huggingFaceToken;
  /// Load the vision encoder so messages can include images (uses more memory).
  final bool supportImage;
  final PreferredBackend preferredBackend;
  final int maxTokens;
  double temperature;
  final bool autoInstall;

  final ValueNotifier<double> downloadProgress = ValueNotifier<double>(0.0);
  InferenceModel? model;

  Future<bool>? _loading;
  Future<void> _queue = Future<void>.value();
  bool _isReady = false;
  static Future<void>? _engineSetup; // FlutterEdgeAi.initialize runs once per app
}
