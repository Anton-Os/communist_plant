import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show Rect;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:google_mlkit_image_labeling/google_mlkit_image_labeling.dart';
import 'package:google_mlkit_object_detection/google_mlkit_object_detection.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

import 'package:communist_plant/services/vision/image_input.dart';

/// A thing ML Kit recognized, with its confidence (0.0 - 1.0).
class Vision_Label {
  const Vision_Label(this.label, this.confidence);
  final String label;
  final double confidence;

  Map<String, dynamic> toJson() => <String, dynamic>{ 'label': label, 'confidence': confidence };
  @override
  String toString() => '$label (${(confidence * 100).round()}%)';
}

/// An object found in the image: where it is and (coarse) what it is.
class Vision_Object {
  const Vision_Object(this.boundingBox, this.labels, { this.trackingId });
  final Rect boundingBox;
  /// ML Kit's base model only knows broad categories: Fashion good, Food, Home good, Place, Plant.
  final List<Vision_Label> labels;
  final int? trackingId;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'box': <double>[ boundingBox.left, boundingBox.top, boundingBox.width, boundingBox.height ],
    'labels': labels.map((l) => l.toJson()).toList(),
  };
}

/// A face, with expression estimates when available (probabilities 0.0 - 1.0, null when unknown).
class Vision_Face {
  const Vision_Face(this.boundingBox, { this.smiling, this.leftEyeOpen, this.rightEyeOpen, this.headTurn, this.headTilt, this.trackingId });
  final Rect boundingBox;
  final double? smiling;
  final double? leftEyeOpen;
  final double? rightEyeOpen;
  /// Degrees the head is turned left/right (Euler Y) and tilted sideways (Euler Z).
  final double? headTurn;
  final double? headTilt;
  final int? trackingId;

  bool get isSmiling => (smiling ?? 0.0) > 0.6;
  bool get eyesClosed => (leftEyeOpen ?? 1.0) < 0.3 && (rightEyeOpen ?? 1.0) < 0.3;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'box': <double>[ boundingBox.left, boundingBox.top, boundingBox.width, boundingBox.height ],
    'smiling': smiling, 'leftEyeOpen': leftEyeOpen, 'rightEyeOpen': rightEyeOpen,
  };
}

/// Everything [ML_Vision.analyze] found in one image.
class Image_Analysis {
  const Image_Analysis({
    this.labels = const <Vision_Label>[],
    this.objects = const <Vision_Object>[],
    this.text = '',
    this.textBlocks = const <String>[],
    this.faces = const <Vision_Face>[],
  });

  final List<Vision_Label> labels;
  final List<Vision_Object> objects;
  /// All recognized text, and the same split into blocks (paragraphs, signs, labels...).
  final String text;
  final List<String> textBlocks;
  final List<Vision_Face> faces;

  bool get isEmpty => labels.isEmpty && objects.isEmpty && text.trim().isEmpty && faces.isEmpty;

  /// A short plain-English summary, e.g. "Looks like: dog, grass, frisbee. 1 face (smiling). Text: "PARK RULES"".
  String get summary {
    final List<String> parts = <String>[];
    if (labels.isNotEmpty) parts.add('Looks like: ${labels.take(5).map((l) => l.label.toLowerCase()).join(', ')}.');
    if (faces.isNotEmpty) {
      final int smiling = faces.where((f) => f.isSmiling).length;
      parts.add('${faces.length} face${faces.length == 1 ? '' : 's'}${smiling > 0 ? ' ($smiling smiling)' : ''}.');
    }
    final String shortText = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (shortText.isNotEmpty) parts.add('Text: "${shortText.length > 80 ? '${shortText.substring(0, 80)}...' : shortText}".');
    return parts.isEmpty ? 'Nothing recognizable.' : parts.join(' ');
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'labels': labels.map((l) => l.toJson()).toList(),
    'objects': objects.map((o) => o.toJson()).toList(),
    'text': text,
    'faces': faces.map((f) => f.toJson()).toList(),
  };
}

/// On-device image recognition with Google ML Kit: labels, objects, text (OCR) and faces. Works offline.
/// Android and iOS only. Detectors are created on first use and reused; call [close] when done.
class ML_Vision {
  ML_Vision({ this.labelThreshold = 0.5, this.textScript = TextRecognitionScript.latin });

  static bool get isSupported => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  /// What's in the picture ("Dog", "Beach", "Smile"...), most confident first.
  Future<List<Vision_Label>> labelImage(Image_Input image) => _withPath(image, _labels);

  /// Where objects are, with coarse categories.
  Future<List<Vision_Object>> detectObjects(Image_Input image) => _withPath(image, _objects);

  /// Text in the picture (signs, documents, screens).
  Future<String> readText(Image_Input image) async => (await _withPath(image, _text)).text;

  /// Faces with smile and eyes-open estimates.
  Future<List<Vision_Face>> detectFaces(Image_Input image) => _withPath(image, _faces);

  /// Runs the chosen detectors on one image. A detector that fails just leaves its part empty.
  Future<Image_Analysis> analyze(Image_Input image, { bool labels = true, bool objects = true, bool text = true, bool faces = true }) =>
    _withPath(image, (String path) async {
      Future<T> safe<T>(bool enabled, Future<T> Function(String) run, T empty) async {
        if (!enabled) return empty;
        try { return await run(path); } catch (e) { print('ML_Vision: $e'); return empty; }
      }
      final List<Vision_Label> foundLabels = await safe(labels, _labels, const <Vision_Label>[]);
      final List<Vision_Object> foundObjects = await safe(objects, _objects, const <Vision_Object>[]);
      final RecognizedText? foundText = await safe<RecognizedText?>(text, _text, null);
      final List<Vision_Face> foundFaces = await safe(faces, _faces, const <Vision_Face>[]);
      return Image_Analysis(
        labels: foundLabels,
        objects: foundObjects,
        text: foundText?.text ?? '',
        textBlocks: foundText?.blocks.map((b) => b.text).toList() ?? const <String>[],
        faces: foundFaces,
      );
    });

  // ------------ Detectors ------------ //

  Future<List<Vision_Label>> _labels(String path) async {
    _labeler ??= ImageLabeler(options: ImageLabelerOptions(confidenceThreshold: labelThreshold));
    final List<ImageLabel> found = await _labeler!.processImage(InputImage.fromFilePath(path));
    found.sort((a, b) => b.confidence.compareTo(a.confidence));
    return found.map((l) => Vision_Label(l.label, l.confidence)).toList();
  }

  Future<List<Vision_Object>> _objects(String path) async {
    _objectDetector ??= ObjectDetector(options: ObjectDetectorOptions(mode: DetectionMode.single, classifyObjects: true, multipleObjects: true));
    final List<DetectedObject> found = await _objectDetector!.processImage(InputImage.fromFilePath(path));
    return found.map((o) => Vision_Object(
      o.boundingBox,
      o.labels.map((l) => Vision_Label(l.text, l.confidence)).toList(),
      trackingId: o.trackingId,
    )).toList();
  }

  Future<RecognizedText> _text(String path) {
    _textRecognizer ??= TextRecognizer(script: textScript);
    return _textRecognizer!.processImage(InputImage.fromFilePath(path));
  }

  Future<List<Vision_Face>> _faces(String path) async {
    _faceDetector ??= FaceDetector(options: FaceDetectorOptions(enableClassification: true, performanceMode: FaceDetectorMode.accurate));
    final List<Face> found = await _faceDetector!.processImage(InputImage.fromFilePath(path));
    return found.map((f) => Vision_Face(
      f.boundingBox,
      smiling: f.smilingProbability,
      leftEyeOpen: f.leftEyeOpenProbability,
      rightEyeOpen: f.rightEyeOpenProbability,
      headTurn: f.headEulerAngleY,
      headTilt: f.headEulerAngleZ,
      trackingId: f.trackingId,
    )).toList();
  }

  /// ML Kit reads images from files: writes bytes to a temporary file for the duration of [run].
  Future<T> _withPath<T>(Image_Input image, Future<T> Function(String path) run) async {
    if (!isSupported) throw UnsupportedError('ML_Vision: ML Kit only runs on Android and iOS');
    final String path = await image.toFilePath();
    try { return await run(path); } finally { await image.cleanUp(); }
  }

  /// Releases every detector.
  Future<void> close() async {
    await _labeler?.close();
    await _objectDetector?.close();
    await _textRecognizer?.close();
    await _faceDetector?.close();
    _labeler = null; _objectDetector = null; _textRecognizer = null; _faceDetector = null;
  }

  /// Minimum label confidence (0.0 - 1.0). Takes effect for new detectors (after [close]).
  final double labelThreshold;
  final TextRecognitionScript textScript;

  ImageLabeler? _labeler;
  ObjectDetector? _objectDetector;
  TextRecognizer? _textRecognizer;
  FaceDetector? _faceDetector;
}
