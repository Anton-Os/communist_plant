import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:path_provider/path_provider.dart';

import 'package:communist_plant/sensors/camera_sensor.dart';

/// An image to recognize or describe, from wherever it came from: encoded bytes (JPEG, PNG...), a file,
/// a [Camera_Frame] or a `dart:ui` [ui.Image]. ML Kit wants a file and language models want bytes;
/// this converts between the two as needed. Call [cleanUp] when done to delete any temporary file it wrote.
class Image_Input {
  Image_Input.bytes(Uint8List bytes) : _bytes = bytes, _path = null;
  Image_Input.file(String path) : _path = path, _bytes = null;
  factory Image_Input.frame(Camera_Frame frame) => Image_Input.bytes(frame.bytes);

  /// Encodes a decoded image (for example from a RepaintBoundary) as PNG.
  static Future<Image_Input> fromUiImage(ui.Image image) async {
    final ByteData? data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) throw StateError('Image_Input: the image could not be encoded');
    return Image_Input.bytes(data.buffer.asUint8List());
  }

  /// The encoded image.
  Future<Uint8List> readBytes() async => _bytes ?? await File(_path!).readAsBytes();

  /// A file holding the image, written to the temporary folder the first time when the image came as bytes.
  Future<String> toFilePath() async {
    if (_path != null) return _path!;
    if (_tempPath != null) return _tempPath!;
    final Directory dir = await getTemporaryDirectory();
    final String ext = extensionFor(mimeTypeOf(_bytes!));
    final File file = File('${dir.path}${Platform.pathSeparator}communist_plant_${DateTime.now().microsecondsSinceEpoch}.$ext');
    await file.writeAsBytes(_bytes!, flush: true);
    _tempPath = file.path;
    return file.path;
  }

  /// Deletes the temporary file written by [toFilePath], if any. The caller's own files are never touched.
  Future<void> cleanUp() async {
    final String? temp = _tempPath;
    _tempPath = null;
    if (temp == null) return;
    try { await File(temp).delete(); } catch (_) {}
  }

  Future<String> get mimeType async => mimeTypeOf(await readBytes());

  /// Guesses the image type from its first bytes. Defaults to "image/jpeg".
  static String mimeTypeOf(Uint8List bytes) {
    bool startsWith(List<int> sig, [int offset = 0]) {
      if (bytes.length < offset + sig.length) return false;
      for (int i = 0; i < sig.length; i++) if (bytes[offset + i] != sig[i]) return false;
      return true;
    }
    if (startsWith(<int>[0xFF, 0xD8, 0xFF])) return 'image/jpeg';
    if (startsWith(<int>[0x89, 0x50, 0x4E, 0x47])) return 'image/png';
    if (startsWith(<int>[0x47, 0x49, 0x46, 0x38])) return 'image/gif';
    if (startsWith(<int>[0x52, 0x49, 0x46, 0x46]) && startsWith(<int>[0x57, 0x45, 0x42, 0x50], 8)) return 'image/webp';
    if (startsWith(<int>[0x42, 0x4D])) return 'image/bmp';
    if (startsWith(<int>[0x66, 0x74, 0x79, 0x70], 4)) { // ISO media: HEIC/HEIF/AVIF
      final String brand = (bytes.length >= 12) ? String.fromCharCodes(bytes.sublist(8, 12)) : '';
      if (brand.startsWith('avi')) return 'image/avif';
      return 'image/heic';
    }
    return 'image/jpeg';
  }

  static String extensionFor(String mimeType) => switch (mimeType) {
    'image/png' => 'png',
    'image/gif' => 'gif',
    'image/webp' => 'webp',
    'image/bmp' => 'bmp',
    'image/heic' => 'heic',
    'image/avif' => 'avif',
    _ => 'jpg',
  };

  final Uint8List? _bytes;
  final String? _path;
  String? _tempPath;
}
