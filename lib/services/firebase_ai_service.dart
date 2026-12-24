import 'dart:async';
import 'dart:typed_data';

// import 'package:firebase_ai/firebase_ai.dart';
// import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/widgets.dart' show Image;

import 'package:communist_plant/services/text/chat.dart';
import 'package:communist_plant/services/vision/image_input.dart';

/// Gemini (chat, image understanding) and Imagen (image generation) through Firebase AI Logic.
///
/// The app must call `Firebase.initializeApp(...)` with its own options before using this service.
/// Uses the Vertex AI backend by default; pass `useVertexAI: false` for the Gemini Developer API.
/* class Firebase_AI_Service extends Chat_Backend {
  Firebase_AI_Service({
    String modelName = 'gemini-2.5-flash',
    this.imageModelName = 'imagen-4.0-fast-generate-001',
    this.useVertexAI = true,
    this.location,
    this.generationConfig,
    ImagenGenerationConfig? imagenConfig,
  }) : _modelName = modelName,
       imagenConfig = imagenConfig ?? ImagenGenerationConfig(numberOfImages: 1, aspectRatio: ImagenAspectRatio.landscape4x3, addWatermark: false);

  @override
  String get name => 'firebase:$modelName';

  /// Ready once Firebase has been initialized by the app.
  @override
  bool get isReady => Firebase.apps.isNotEmpty;

  @override
  Future<bool> get ready async => isReady;

  @override
  bool get supportsImages => true;

  // ------------ Chat ------------ //

  @override
  Future<String?> reply(List<Chat_Message> history, { String? system }) async {
    final GenerativeModel? model = _model(_systemFor(history, system));
    if (model == null) return null;
    try {
      final GenerateContentResponse response = await model.generateContent(toContents(history));
      final String text = (response.text ?? '').trim();
      return text.isEmpty ? null : text;
    } catch (e) {
      print('Firebase_AI_Service: generateContent failed: $e');
      return null;
    }
  }

  @override
  Stream<String> replyStream(List<Chat_Message> history, { String? system }) async* {
    final GenerativeModel? model = _model(_systemFor(history, system));
    if (model == null) return;
    await for (final GenerateContentResponse chunk in model.generateContentStream(toContents(history))) {
      final String? text = chunk.text;
      if (text != null && text.isNotEmpty) yield text;
    }
  }

  /// Converts shared chat messages to Gemini contents. System messages are folded into the system instruction instead.
  static List<Content> toContents(List<Chat_Message> history) {
    final List<Content> contents = <Content>[];
    for (final Chat_Message m in history) {
      if (m.role == Chat_Role.system) continue;
      if (contents.isEmpty && m.role == Chat_Role.assistant) continue; // Gemini expects the user to speak first
      final List<Part> parts = <Part>[
        if (m.text.isNotEmpty) TextPart(m.text),
        for (final Uint8List image in m.images) InlineDataPart(Image_Input.mimeTypeOf(image), image),
      ];
      if (parts.isEmpty) continue;
      contents.add((m.role == Chat_Role.assistant) ? Content.model(parts) : Content.multi(parts));
    }
    return contents;
  }

  /// The system prompt plus any system messages found in the history.
  static String? _systemFor(List<Chat_Message> history, String? system) {
    final List<String> parts = <String>[
      if (system != null && system.trim().isNotEmpty) system.trim(),
      for (final Chat_Message m in history) if (m.role == Chat_Role.system && m.text.trim().isNotEmpty) m.text.trim(),
    ];
    return parts.isEmpty ? null : parts.join('\n');
  }

  /// One model per system prompt (Firebase fixes the system instruction when the model is created).
  GenerativeModel? _model(String? system) {
    if (!isReady) {
      print('Firebase_AI_Service: Firebase is not initialized, call Firebase.initializeApp() first');
      return null;
    }
    final String key = system ?? '';
    final GenerativeModel? cached = _models[key];
    if (cached != null) return cached;
    if (_models.length >= 16) _models.remove(_models.keys.first); // many personas: keep the cache small
    final GenerativeModel model = _ai.generativeModel(
      model: modelName,
      generationConfig: generationConfig,
      systemInstruction: (system == null) ? null : Content.system(system),
    );
    _models[key] = model;
    return model;
  }

  FirebaseAI get _ai => useVertexAI ? FirebaseAI.vertexAI(location: location) : FirebaseAI.googleAI();

  // ------------ Images ------------ //

  /// Generates an image with Imagen. Returns the encoded image bytes, or null if it failed or was filtered.
  Future<Uint8List?> generateImage(String prompt) async {
    if (!isReady) return null;
    try {
      _imagen ??= _ai.imagenModel(model: imageModelName, generationConfig: imagenConfig);
      final response = await _imagen!.generateImages(prompt); // (the response type isn't exported by firebase_ai)
      if (response.filteredReason != null) print('Firebase_AI_Service: image filtered: ${response.filteredReason}');
      if (response.images.isEmpty) return null;
      imageGenCount++;
      return response.images.first.bytesBase64Encoded;
    } catch (e) {
      print('Firebase_AI_Service: image generation failed: $e');
      return null;
    }
  }

  /// [generateImage] as a widget, ready to show.
  Future<Image?> promptToImg(String prompt) async {
    final Uint8List? bytes = await generateImage(prompt);
    return (bytes == null) ? null : Image.memory(bytes);
  }

  // ------------ Settings ------------ //

  /// Gemini model for chat. Changing it clears the cached models.
  String get modelName => _modelName;
  set modelName(String value) { _modelName = value; _models.clear(); }

  final String imageModelName;
  final bool useVertexAI;
  /// Vertex AI region (e.g. "us-central1"), null for the default.
  final String? location;
  /// Temperature, max tokens etc. for chat, null for the model defaults.
  final GenerationConfig? generationConfig;
  final ImagenGenerationConfig imagenConfig;
  int imageGenCount = 0;

  String _modelName;
  final Map<String, GenerativeModel> _models = <String, GenerativeModel>{};
  ImagenModel? _imagen;
} */
