import 'dart:async';

import 'package:communist_plant/services/text/chat.dart';
import 'package:communist_plant/services/text/dialogue.dart';
import 'package:communist_plant/services/vision/image_input.dart';
import 'package:communist_plant/services/mlkit_vision.dart';

/// What [Image_Recognizer.recognize] found: ML Kit's on-device analysis plus a caption.
class Image_Description {
  const Image_Description(this.analysis, this.caption, { this.captionedBy });

  final Image_Analysis analysis;
  /// A sentence or two from a vision model when one was available, otherwise ML Kit's [Image_Analysis.summary].
  final String caption;
  /// Name of the backend that wrote the caption, null when it came from ML Kit.
  final String? captionedBy;

  Map<String, dynamic> toJson() => <String, dynamic>{ 'caption': caption, 'captionedBy': captionedBy, ...analysis.toJson() };
  @override
  String toString() => caption;
}

/// Recognizes images by combining fast on-device ML Kit detection (labels, objects, text, faces) with an
/// optional vision-capable [describer] (Firebase Gemini, a Gemma_Service with images on, an Ollama llava model,
/// or a Dialogue_Service of several) that writes a natural caption. Without a describer, or when it fails,
/// the caption is built from ML Kit's findings.
class Image_Recognizer {
  Image_Recognizer({ ML_Vision? vision, this.describer, this.prompt = 'Describe what is in this picture in one or two sentences.' })
    : vision = vision ?? ML_Vision();

  final ML_Vision vision;
  Chat_Backend? describer;
  String prompt;

  Future<Image_Description> recognize(Image_Input image, { bool caption = true, String? system }) async {
    Image_Analysis analysis = const Image_Analysis();
    if (ML_Vision.isSupported) {
      try { analysis = await vision.analyze(image); } catch (e) { print('Image_Recognizer: ML Kit failed: $e'); }
    }

    final Chat_Backend? model = describer;
    if (caption && model != null && model.supportsImages) {
      try {
        final String? text = await model.describeImage(await image.readBytes(), prompt: _promptWith(analysis), system: system);
        if (text != null && text.trim().isNotEmpty) {
          final String by = (model is Dialogue_Service) ? (model.lastBackend?.name ?? model.name) : model.name;
          return Image_Description(analysis, text.trim(), captionedBy: by);
        }
      } catch (e) { print('Image_Recognizer: ${model.name} could not describe the image: $e'); }
    }
    return Image_Description(analysis, analysis.summary);
  }

  /// Gives the vision model ML Kit's findings as hints (cheap, and helps small models).
  String _promptWith(Image_Analysis analysis) => analysis.isEmpty ? prompt : '$prompt\nHints from an on-device detector: ${analysis.summary}';
}

