import 'dart:async';
import 'dart:io' show File;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:record/record.dart';

/// A slice of microphone audio: 16-bit little-endian PCM, interleaved when there's more than one channel.
class Audio_Chunk {
  Audio_Chunk(this.bytes, { required this.sampleRate, required this.channels, required this.capturedAt });

  /// Raw PCM bytes (always an even number).
  final Uint8List bytes;
  final int sampleRate;
  final int channels;
  /// When the chunk arrived (its audio ends about now).
  final DateTime capturedAt;

  /// The samples as signed 16-bit integers (interleaved by channel).
  Int16List get samples => _samples ??= Pcm.toInt16(bytes);
  Int16List? _samples;

  int get frameCount => bytes.lengthInBytes ~/ (2 * channels);
  Duration get duration => Duration(microseconds: (frameCount * 1000000) ~/ sampleRate);

  /// Loudness, 0.0 (silence) - 1.0 (full scale).
  double get rms => _rms ??= Pcm.rms(samples);
  double? _rms;
  /// Loudness in dBFS: 0 is full scale, -90 or so is near silence ([Pcm.silenceDb] for digital silence).
  double get dbfs => Pcm.toDbfs(rms);
  /// The loudest sample, 0.0 - 1.0.
  double get peak => Pcm.peak(samples);
}

/// A finished recording, as PCM with its format.
class Audio_Clip {
  Audio_Clip(this.pcm, { required this.sampleRate, required this.channels });

  final Uint8List pcm;
  final int sampleRate;
  final int channels;

  Duration get duration => Duration(microseconds: (pcm.lengthInBytes ~/ (2 * channels)) * 1000000 ~/ sampleRate);
  bool get isEmpty => pcm.isEmpty;

  /// The clip as a playable/uploadable WAV file.
  Uint8List toWav() => Pcm.wav(pcm, sampleRate: sampleRate, channels: channels);

  /// Writes the WAV to [path] and returns the file.
  Future<File> saveWav(String path) => File(path).writeAsBytes(toWav(), flush: true);
}

/// Decides when someone is talking from chunk loudness: on when a chunk is louder than [thresholdDb], off again only after
/// [hangover] of quieter audio (so pauses between words don't flicker it off). Pure logic, no microphone.
class Voice_Activity_Detector {
  Voice_Activity_Detector({ this.thresholdDb = -42.0, this.hangover = const Duration(milliseconds: 700) });

  double thresholdDb;
  Duration hangover;

  bool get isActive => _active;
  bool _active = false;
  DateTime? _lastLoud;

  /// Feeds one chunk's loudness; returns whether voice is active afterwards.
  bool add(double dbfs, DateTime at) {
    if (dbfs >= thresholdDb) {
      _lastLoud = at;
      _active = true;
    } else if (_active && (_lastLoud == null || at.difference(_lastLoud!) >= hangover)) {
      _active = false;
    }
    return _active;
  }

  void reset() { _active = false; _lastLoud = null; }
}

/// PCM helpers (pure, no plugins).
abstract final class Pcm {
  /// Reported for digital silence instead of -infinity.
  static const double silenceDb = -120.0;

  /// Little-endian bytes → signed 16-bit samples. A trailing odd byte is ignored.
  static Int16List toInt16(Uint8List bytes) {
    final int count = bytes.lengthInBytes ~/ 2;
    final ByteData data = ByteData.sublistView(bytes);
    final Int16List out = Int16List(count);
    for (int i = 0; i < count; i++) out[i] = data.getInt16(i * 2, Endian.little);
    return out;
  }

  /// Samples → little-endian bytes.
  static Uint8List fromInt16(Int16List samples) {
    final ByteData data = ByteData(samples.length * 2);
    for (int i = 0; i < samples.length; i++) data.setInt16(i * 2, samples[i], Endian.little);
    return data.buffer.asUint8List();
  }

  /// Root mean square, normalized to 0.0 - 1.0.
  static double rms(Int16List samples) {
    if (samples.isEmpty) return 0.0;
    double sum = 0.0;
    for (final int s in samples) sum += s.toDouble() * s;
    return math.sqrt(sum / samples.length) / 32768.0;
  }

  static double peak(Int16List samples) {
    int max = 0;
    for (final int s in samples) { final int a = s.abs(); if (a > max) max = a; }
    return max / 32768.0;
  }

  /// A 0.0 - 1.0 level in decibels relative to full scale.
  static double toDbfs(double level) => (level <= 0.0) ? silenceDb : math.max(silenceDb, 20.0 * math.log(level) / math.ln10);

  /// A WAV (RIFF, 16-bit PCM) file around [pcm].
  static Uint8List wav(Uint8List pcm, { required int sampleRate, int channels = 1 }) {
    const int bitsPerSample = 16;
    final int byteRate = sampleRate * channels * bitsPerSample ~/ 8;
    final int blockAlign = channels * bitsPerSample ~/ 8;
    final ByteData header = ByteData(44);
    void ascii(int offset, String text) { for (int i = 0; i < text.length; i++) header.setUint8(offset + i, text.codeUnitAt(i)); }
    ascii(0, 'RIFF');
    header.setUint32(4, 36 + pcm.lengthInBytes, Endian.little);
    ascii(8, 'WAVE');
    ascii(12, 'fmt ');
    header.setUint32(16, 16, Endian.little);          // fmt chunk size
    header.setUint16(20, 1, Endian.little);           // PCM
    header.setUint16(22, channels, Endian.little);
    header.setUint32(24, sampleRate, Endian.little);
    header.setUint32(28, byteRate, Endian.little);
    header.setUint16(32, blockAlign, Endian.little);
    header.setUint16(34, bitsPerSample, Endian.little);
    ascii(36, 'data');
    header.setUint32(40, pcm.lengthInBytes, Endian.little);
    final BytesBuilder out = BytesBuilder(copy: false)
      ..add(header.buffer.asUint8List())
      ..add(pcm);
    return out.takeBytes();
  }
}

/// The microphone as a live audio stream (16-bit PCM chunks via the `record` package), with loudness levels,
/// voice activity, and fixed-length recordings.
///
///  1. `await microphone.start()` (asks for permission the first time),
///  2. listen to [audioStream] for raw chunks, [levels] for dBFS, or [voiceActivity] for talking / not talking,
///  3. `await microphone.stop()`. Or call [recordFor] for a clip of a set length.
///
/// The microphone can only be used by one thing at a time: don't run it while speech_to_text is listening.
/// Needs RECORD_AUDIO (Android) and NSMicrophoneUsageDescription (iOS / macOS) in the host app.
class Microphone_Sensor {
  Microphone_Sensor({
    this.sampleRate = 16000,
    this.channels = 1,
    this.autoGain = false,
    this.echoCancel = false,
    this.noiseSuppress = false,
    Voice_Activity_Detector? voiceDetector,
  }) : voiceDetector = voiceDetector ?? Voice_Activity_Detector();

  /// Samples per second. 16000 suits speech and most speech models; 44100 / 48000 for music.
  final int sampleRate;
  final int channels;
  final bool autoGain;
  final bool echoCancel;
  final bool noiseSuppress;
  final Voice_Activity_Detector voiceDetector;

  // ------------ Streams ------------ //

  /// Raw audio while recording.
  Stream<Audio_Chunk> get audioStream => _chunks.stream;

  /// Loudness of each chunk in dBFS (0 = full scale), for meters.
  Stream<double> get levels => _levels.stream;

  /// True when someone starts talking, false after they stop (see [Voice_Activity_Detector]).
  Stream<bool> get voiceActivity => _voice.stream;

  /// The most recent chunk's loudness in dBFS.
  double get level => _level;

  bool get isRecording => _subscription != null;
  bool get isPaused => _isPaused;

  /// The last error from the recorder, if any.
  Object? get error => _error;

  // ------------ Control ------------ //

  /// Whether the app may use the microphone (asks the user the first time).
  Future<bool> hasPermission() async {
    try { return await _rec.hasPermission(); } catch (e) { _error = e; return false; }
  }

  /// Starts streaming. Returns false without permission or when the platform can't stream 16-bit PCM.
  Future<bool> start() async {
    if (isRecording) return true;
    _error = null;
    try {
      if (!await _rec.hasPermission()) {
        print('Microphone_Sensor: no microphone permission');
        return false;
      }
      if (!await _rec.isEncoderSupported(AudioEncoder.pcm16bits)) {
        print('Microphone_Sensor: 16-bit PCM streaming is not supported here');
        return false;
      }
      final Stream<Uint8List> stream = await _rec.startStream(RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: sampleRate,
        numChannels: channels,
        autoGain: autoGain,
        echoCancel: echoCancel,
        noiseSuppress: noiseSuppress,
      ));
      _leftover = null;
      _isPaused = false;
      voiceDetector.reset();
      _subscription = stream.listen(_onBytes, onError: (Object e) {
        _error = e;
        print('Microphone_Sensor: stream error: $e');
        if (!_chunks.isClosed) _chunks.addError(e);
      }, onDone: () { _subscription = null; });
      return true;
    } catch (e) {
      _error = e;
      print('Microphone_Sensor: could not start: $e');
      return false;
    }
  }

  Future<void> pause() async {
    if (!isRecording || _isPaused) return;
    await _rec.pause();
    _isPaused = true;
  }

  Future<void> resume() async {
    if (!isRecording || !_isPaused) return;
    await _rec.resume();
    _isPaused = false;
  }

  /// Stops streaming (the streams stay open for the next [start]).
  Future<void> stop() async {
    final StreamSubscription<Uint8List>? sub = _subscription;
    _subscription = null;
    try { await _recorder?.stop(); } catch (e) { _error = e; }
    await sub?.cancel();
    _isPaused = false;
    if (voiceDetector.isActive) {
      voiceDetector.reset();
      if (!_voice.isClosed) _voice.add(false);
    }
  }

  /// Records [length] of audio (starting and stopping the microphone if it wasn't already running).
  /// Null when the microphone couldn't start.
  Future<Audio_Clip?> recordFor(Duration length) async {
    final bool wasRecording = isRecording;
    if (!wasRecording && !await start()) return null;
    final BytesBuilder pcm = BytesBuilder(copy: false);
    final StreamSubscription<Audio_Chunk> sub = audioStream.listen((chunk) => pcm.add(chunk.bytes));
    await Future<void>.delayed(length);
    await sub.cancel();
    if (!wasRecording) await stop();
    return Audio_Clip(pcm.takeBytes(), sampleRate: sampleRate, channels: channels);
  }

  Future<void> dispose() async {
    await stop();
    await _recorder?.dispose();
    _recorder = null;
    await _chunks.close();
    await _levels.close();
    await _voice.close();
  }

  // ------------ Internals ------------ //

  void _onBytes(Uint8List bytes) {
    // a frame (one sample per channel) can be split across platform buffers: carry the partial frame into the next chunk
    Uint8List data = bytes;
    final Uint8List? carry = _leftover;
    if (carry != null && carry.isNotEmpty) {
      data = Uint8List(carry.length + bytes.length)
        ..setRange(0, carry.length, carry)
        ..setRange(carry.length, carry.length + bytes.length, bytes);
    }
    final int frameBytes = 2 * channels;
    final int usable = data.length - data.length % frameBytes;
    _leftover = (usable < data.length) ? Uint8List.fromList(data.sublist(usable)) : null;
    if (usable == 0) return;
    final Audio_Chunk chunk = Audio_Chunk(Uint8List.sublistView(data, 0, usable), sampleRate: sampleRate, channels: channels, capturedAt: DateTime.now());

    _level = chunk.dbfs;
    final bool wasActive = voiceDetector.isActive;
    final bool active = voiceDetector.add(_level, chunk.capturedAt);
    if (!_chunks.isClosed) _chunks.add(chunk);
    if (!_levels.isClosed) _levels.add(_level);
    if (active != wasActive && !_voice.isClosed) _voice.add(active);
  }

  AudioRecorder get _rec => _recorder ??= AudioRecorder(); // created on first use, so constructing this touches no plugin
  AudioRecorder? _recorder;
  StreamSubscription<Uint8List>? _subscription;
  Uint8List? _leftover;
  bool _isPaused = false;
  double _level = Pcm.silenceDb;
  Object? _error;
  final StreamController<Audio_Chunk> _chunks = StreamController<Audio_Chunk>.broadcast();
  final StreamController<double> _levels = StreamController<double>.broadcast();
  final StreamController<bool> _voice = StreamController<bool>.broadcast();
}
