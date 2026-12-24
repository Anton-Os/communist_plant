import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb, protected;
import 'package:flutter/widgets.dart';

import 'package:communist_plant/sensors/camera_sensor.dart';

// Live video as raw pixels, from whatever this device has:
//  - Camera_Video_Feed: the phone's cameras through Camera_Sensor (Android and iOS). Frames are still captures,
//    so a few to a dozen frames a second depending on the device.
//  - Ffmpeg_Video_Feed: webcams on Windows (DirectShow), macOS (AVFoundation) and Linux (Video4Linux2), read through
//    an `ffmpeg` executable found on the PATH, which streams raw RGBA frames into the app. No plugin needed.
//  - Pattern_Video_Feed: an animated test card drawn in Dart, so anything built on a feed also works without a camera.
//
// Every feed delivers Video_Frame (RGBA, rows top to bottom) on a broadcast stream, keeps the latest frame and
// measures its own frame rate. Video_Feed.listDevices() lists what can be opened here and Video_Feed.open() opens it.

/// One video frame: [width] x [height] RGBA pixels, rows from top to bottom.
class Video_Frame {
  Video_Frame({ required this.width, required this.height, required this.rgba, DateTime? capturedAt, this.index = 0, this.isMirrored = false })
      : capturedAt = capturedAt ?? DateTime.now();

  final int width;
  final int height;
  /// width * height * 4 bytes in red, green, blue, alpha order.
  final Uint8List rgba;
  final DateTime capturedAt;
  /// Frames counted since the feed started.
  final int index;
  /// From a front (selfie) camera, which people expect to see mirrored.
  final bool isMirrored;

  double get aspect => (height > 0)? width / height : 1.0;
  bool get isValid => width > 0 && height > 0 && rgba.lengthInBytes >= width * height * 4;

  /// The pixels as opaque 0xAARRGGBB values (the layout of Rasteron and of most image code), mirrored left to right
  /// when [mirror] is true. Writes into [into] when it has room for width * height values.
  Uint32List toArgb({ bool mirror = false, Uint32List? into }){
    final int count = width * height;
    final Uint32List out = (into != null && into.length >= count)? into : Uint32List(count);
    if(!isValid) return out;
    for(int y = 0; y < height; y++){
      final int row = y * width;
      for(int x = 0; x < width; x++){
        final int s = (row + ((mirror)? width - 1 - x : x)) * 4;
        out[row + x] = 0xFF000000 | (rgba[s] << 16) | (rgba[s + 1] << 8) | rgba[s + 2];
      }
    }
    return out;
  }

  /// Average color, 0 to 1 per channel, from every [step]th pixel.
  ({double r, double g, double b}) average({ int step = 7 }){
    if(!isValid) return (r: 0.0, g: 0.0, b: 0.0);
    double r = 0.0, g = 0.0, b = 0.0;
    int n = 0;
    final int count = width * height;
    for(int p = 0; p < count; p += math.max(step, 1)){
      r += rgba[p * 4]; g += rgba[p * 4 + 1]; b += rgba[p * 4 + 2];
      n++;
    }
    final double scale = 1.0 / (255.0 * math.max(n, 1));
    return (r: r * scale, g: g * scale, b: b * scale);
  }

  /// A copy no wider than [maxWidth] (nearest neighbor), or this frame when it already fits.
  Video_Frame scaledTo(int maxWidth){
    if(maxWidth <= 0 || width <= maxWidth || !isValid) return this;
    final int w = maxWidth, h = math.max(1, (height * maxWidth / width).round());
    final Uint8List out = Uint8List(w * h * 4);
    for(int y = 0; y < h; y++){
      final int sy = math.min(height - 1, (y * height) ~/ h);
      for(int x = 0; x < w; x++){
        final int sx = math.min(width - 1, (x * width) ~/ w);
        final int s = (sy * width + sx) * 4, d = (y * w + x) * 4;
        out[d] = rgba[s]; out[d + 1] = rgba[s + 1]; out[d + 2] = rgba[s + 2]; out[d + 3] = rgba[s + 3];
      }
    }
    return Video_Frame(width: w, height: h, rgba: out, capturedAt: capturedAt, index: index, isMirrored: isMirrored);
  }

  /// Decodes an encoded image (JPEG, PNG, WebP...) into a frame no wider than [maxWidth]; null when it can't be read.
  static Future<Video_Frame?> decode(Uint8List encoded, { int maxWidth = 640, DateTime? capturedAt, int index = 0, bool isMirrored = false }) async {
    try {
      final ui.ImmutableBuffer buffer = await ui.ImmutableBuffer.fromUint8List(encoded);
      final ui.ImageDescriptor descriptor = await ui.ImageDescriptor.encoded(buffer);
      final int width = (maxWidth > 0)? math.min(descriptor.width, maxWidth) : descriptor.width;
      final ui.Codec codec = await descriptor.instantiateCodec(targetWidth: width);
      final ui.Image image = (await codec.getNextFrame()).image;
      final ByteData? bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final int w = image.width, h = image.height;
      image.dispose();
      codec.dispose();
      descriptor.dispose();
      buffer.dispose();
      if(bytes == null) return null;
      return Video_Frame(width: w, height: h, rgba: bytes.buffer.asUint8List(bytes.offsetInBytes, w * h * 4),
        capturedAt: capturedAt, index: index, isMirrored: isMirrored);
    } catch (e) {
      print('Video_Frame: could not decode a frame: $e');
      return null;
    }
  }
}

/// What kind of source a feed reads.
enum VIDEO_Kind { Camera, Desktop, Pattern }

/// Something a Video_Feed can open: a phone camera, a desktop webcam (by its ffmpeg input name) or the test pattern.
class Video_Device {
  const Video_Device(this.name, this.kind, { this.input = '', this.isFront = false });

  final String name;
  final VIDEO_Kind kind;
  /// How ffmpeg opens a desktop device: the DirectShow name, the AVFoundation index, or a /dev/video path.
  final String input;
  /// A phone's front camera.
  final bool isFront;

  static const Video_Device backCamera = Video_Device('Back camera', VIDEO_Kind.Camera);
  static const Video_Device frontCamera = Video_Device('Front camera', VIDEO_Kind.Camera, isFront: true);
  static const Video_Device pattern = Video_Device('Test pattern', VIDEO_Kind.Pattern);

  @override
  bool operator ==(Object other) => other is Video_Device && other.name == name && other.kind == kind && other.input == input && other.isFront == isFront;

  @override
  int get hashCode => Object.hash(name, kind, input, isFront);

  @override
  String toString() => 'Video_Device($name, ${kind.name}${input.isEmpty ? '' : ', $input'})';
}

/// Frames per second over a sliding window of arrival times.
class Frame_Rate_Meter {
  Frame_Rate_Meter({ this.window = const Duration(seconds: 2) });

  final Duration window;
  final List<DateTime> _times = <DateTime>[];

  void add(DateTime at){
    _times.add(at);
    while(_times.length > 2 && at.difference(_times.first) > window) _times.removeAt(0);
  }

  double get framesPerSecond {
    if(_times.length < 2) return 0.0;
    final int micros = _times.last.difference(_times.first).inMicroseconds;
    return (micros <= 0)? 0.0 : (_times.length - 1) * 1000000.0 / micros;
  }

  void reset() => _times.clear();
}

/// A live source of Video_Frame. Start it, listen to [frames] (or poll [latest]), stop it when done.
abstract class Video_Feed {
  Video_Feed(this.device);

  final Video_Device device;

  /// Every frame as it arrives.
  Stream<Video_Frame> get frames => _frames.stream;

  /// The newest frame, null before the first one.
  Video_Frame? get latest => _latest;

  /// What the feed is doing, or why it stopped, for the interface.
  String get status => _status;

  double get framesPerSecond => _meter.framesPerSecond;
  int get frameCount => _count;

  bool get isRunning;

  /// Starts delivering frames; false (with [status] saying why) when the source can't be opened.
  Future<bool> start();

  /// Stops delivering frames; [start] may be called again.
  Future<void> stop();

  /// Stops for good and closes [frames].
  Future<void> dispose() async {
    await stop();
    if(!_frames.isClosed) await _frames.close();
  }

  /// A widget that must be on screen while the feed runs (the native camera preview), null when none is needed.
  Widget? buildPreview({ Key? key }) => null;

  @protected
  set status(String value){ _status = value; }

  /// Hands [frame] to the listeners. Subclasses call this for every new frame.
  @protected
  void emit(Video_Frame frame){
    _latest = frame;
    _count++;
    _meter.add(frame.capturedAt);
    if(!_frames.isClosed) _frames.add(frame);
  }

  /// Index for the next frame.
  @protected
  int get nextIndex => _count;

  @protected
  void resetCounters(){ _count = 0; _meter.reset(); }

  final StreamController<Video_Frame> _frames = StreamController<Video_Frame>.broadcast();
  final Frame_Rate_Meter _meter = Frame_Rate_Meter();
  Video_Frame? _latest;
  String _status = 'stopped';
  int _count = 0;

  // ------------ Devices ------------ //

  /// Sources available on this device: the phone's cameras on Android and iOS, the webcams ffmpeg sees on desktops
  /// (when it's installed), then the test pattern.
  static Future<List<Video_Device>> listDevices({ bool includePattern = true, String ffmpeg = 'ffmpeg' }) async {
    final List<Video_Device> devices = <Video_Device>[];
    if(Camera_Sensor.isSupported){
      devices.addAll(const <Video_Device>[ Video_Device.backCamera, Video_Device.frontCamera ]);
    } else if(Ffmpeg_Video_Feed.isSupported){
      try {
        devices.addAll(await Ffmpeg_Video_Feed.listDevices(executable: ffmpeg));
      } catch (e) {
        print('Video_Feed: no desktop cameras: $e');
      }
    }
    if(includePattern) devices.add(Video_Device.pattern);
    return devices;
  }

  /// A feed for [device] (not started). [maxWidth] limits the frame width of cameras; desktop webcams are scaled to
  /// [width] x [height] by ffmpeg.
  static Video_Feed open(Video_Device device, { int maxWidth = 640, int width = 640, int height = 360, int fps = 30, String ffmpeg = 'ffmpeg' }) =>
    switch(device.kind){
      VIDEO_Kind.Camera => Camera_Video_Feed(front: device.isFront, maxWidth: maxWidth),
      VIDEO_Kind.Desktop => Ffmpeg_Video_Feed(device, width: width, height: height, fps: fps, executable: ffmpeg),
      VIDEO_Kind.Pattern => Pattern_Video_Feed(),
    };
}

// ------------ Phone cameras ------------ //

/// The back or front camera of a phone through Camera_Sensor. Put [buildPreview] on screen first (the native camera
/// only runs while its preview is shown, a small corner tile is enough), then [start].
class Camera_Video_Feed extends Video_Feed {
  Camera_Video_Feed({ bool front = false, this.interval = const Duration(milliseconds: 120), this.maxWidth = 640, Camera_Sensor? sensor })
      : sensor = sensor ?? Camera_Sensor(useFrontCamera: front),
        super((front)? Video_Device.frontCamera : Video_Device.backCamera);

  final Camera_Sensor sensor;
  /// Time between capture attempts; a capture still running skips the tick.
  final Duration interval;
  final int maxWidth;

  static bool get isSupported => Camera_Sensor.isSupported;

  @override
  bool get isRunning => _subscription != null;

  @override
  Widget? buildPreview({ Key? key }) => sensor.buildPreview(key: key);

  @override
  Future<bool> start() async {
    if(isRunning) return true;
    if(!isSupported){ status = 'Cameras are only available on Android and iOS'; return false; }
    status = 'Opening the ${device.name.toLowerCase()}';
    if(!await sensor.waitUntilReady()){
      status = sensor.error ?? 'The camera did not start (is its preview on screen, and was the permission granted?)';
      return false;
    }
    resetCounters();
    _subscription = sensor.frameStream(interval: interval).listen(_onFrame,
      onError: (Object e){ status = 'Camera error: $e'; });
    status = device.name;
    return true;
  }

  Future<void> _onFrame(Camera_Frame frame) async {
    if(_isDecoding) return; // decoding takes longer than capturing on some phones: skip rather than queue
    _isDecoding = true;
    try {
      final Video_Frame? decoded = await Video_Frame.decode(frame.bytes, maxWidth: maxWidth, capturedAt: frame.capturedAt,
        index: nextIndex, isMirrored: frame.isFrontCamera);
      if(decoded != null && isRunning) emit(decoded);
    } finally {
      _isDecoding = false;
    }
  }

  @override
  Future<void> stop() async {
    await _subscription?.cancel();
    _subscription = null;
    status = 'stopped';
  }

  @override
  Future<void> dispose() async {
    await super.dispose();
    sensor.dispose();
  }

  StreamSubscription<Camera_Frame>? _subscription;
  bool _isDecoding = false;
}

// ------------ Desktop webcams through ffmpeg ------------ //

/// Cuts a byte stream into frames of [frameBytes] each (raw video arriving in arbitrary chunks).
class Raw_Frame_Assembler {
  Raw_Frame_Assembler(this.frameBytes) : _buffer = Uint8List(math.max(frameBytes, 1));

  final int frameBytes;
  final Uint8List _buffer;
  int _filled = 0;

  /// Bytes waiting for the rest of their frame.
  int get pending => _filled;

  /// Adds [chunk]; returns the frames it completed (copies the caller may keep).
  List<Uint8List> add(List<int> chunk){
    final List<Uint8List> done = <Uint8List>[];
    if(frameBytes <= 0) return done;
    int offset = 0;
    while(offset < chunk.length){
      final int take = math.min(frameBytes - _filled, chunk.length - offset);
      _buffer.setRange(_filled, _filled + take, chunk, offset);
      _filled += take;
      offset += take;
      if(_filled == frameBytes){
        done.add(Uint8List.fromList(_buffer));
        _filled = 0;
      }
    }
    return done;
  }

  void reset(){ _filled = 0; }
}

/// A desktop webcam read by an `ffmpeg` process: ffmpeg opens the camera (DirectShow on Windows, AVFoundation on macOS,
/// Video4Linux2 on Linux), scales it to [width] x [height] (letterboxed) and writes raw RGBA frames to its standard
/// output. ffmpeg must be installed and on the PATH (or give its full path as [executable]).
class Ffmpeg_Video_Feed extends Video_Feed {
  Ffmpeg_Video_Feed(super.device, { this.width = 640, this.height = 360, this.fps = 30, this.executable = 'ffmpeg' });

  final int width;
  final int height;
  final int fps;
  final String executable;

  static bool get isSupported => !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

  /// True when [executable] runs.
  static Future<bool> isAvailable({ String executable = 'ffmpeg' }) async {
    if(!isSupported) return false;
    try {
      final ProcessResult result = await Process.run(executable, const <String>[ '-hide_banner', '-version' ]).timeout(const Duration(seconds: 5));
      return result.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  /// Webcams ffmpeg can open here; empty when ffmpeg is missing or sees none.
  static Future<List<Video_Device>> listDevices({ String executable = 'ffmpeg' }) async {
    if(!isSupported) return const <Video_Device>[];
    if(Platform.isLinux) return _linuxDevices();
    final List<String> args = (Platform.isWindows)
      ? const <String>[ '-hide_banner', '-list_devices', 'true', '-f', 'dshow', '-i', 'dummy' ]
      : const <String>[ '-hide_banner', '-f', 'avfoundation', '-list_devices', 'true', '-i', '' ];
    final ProcessResult result;
    try {
      result = await Process.run(executable, args).timeout(const Duration(seconds: 8));
    } catch (_) {
      return const <Video_Device>[]; // no ffmpeg
    }
    final String log = '${result.stdout}\n${result.stderr}'; // the list goes to stderr
    if(Platform.isWindows) return <Video_Device>[ for(final String name in parseDshowDevices(log)) Video_Device(name, VIDEO_Kind.Desktop, input: name) ];
    return <Video_Device>[ for(final (int index, String name) in parseAvfoundationDevices(log)) Video_Device(name, VIDEO_Kind.Desktop, input: '$index') ];
  }

  static List<Video_Device> _linuxDevices(){
    final Directory dev = Directory('/dev');
    if(!dev.existsSync()) return const <Video_Device>[];
    final List<String> paths = <String>[
      for(final FileSystemEntity e in dev.listSync()) if(RegExp(r'/video\d+$').hasMatch(e.path)) e.path
    ]..sort((String a, String b) => _trailingNumber(a).compareTo(_trailingNumber(b)));
    return <Video_Device>[
      for(final String path in paths) Video_Device(_linuxName(path) ?? 'Camera ${path.split('/').last}', VIDEO_Kind.Desktop, input: path)
    ];
  }

  static int _trailingNumber(String path) => int.tryParse(RegExp(r'(\d+)$').firstMatch(path)?.group(1) ?? '') ?? 0;

  static String? _linuxName(String path){
    try {
      final File name = File('/sys/class/video4linux/${path.split('/').last}/name');
      if(name.existsSync()){
        final String text = name.readAsStringSync().trim();
        return (text.isEmpty)? null : '$text (${path.split('/').last})';
      }
    } catch (_) {}
    return null;
  }

  /// Video devices in the output of `ffmpeg -list_devices true -f dshow -i dummy`, in both the current format
  /// (`"Name" (video)`) and the older one (names listed under "DirectShow video devices").
  static List<String> parseDshowDevices(String log){
    final List<String> names = <String>[];
    bool isVideoSection = false;
    final RegExp quoted = RegExp(r'"([^"]+)"\s*(?:\((video|audio|none|audio, video|video, audio)\))?');
    for(final String line in const LineSplitter().convert(log)){
      if(line.contains('DirectShow video devices')){ isVideoSection = true; continue; }
      if(line.contains('DirectShow audio devices')){ isVideoSection = false; continue; }
      if(line.contains('Alternative name')) continue;
      final RegExpMatch? match = quoted.firstMatch(line);
      if(match == null) continue;
      final String name = match.group(1)!;
      final String? kind = match.group(2);
      final bool isVideo = (kind != null)? kind.contains('video') : isVideoSection;
      if(isVideo && !names.contains(name)) names.add(name);
    }
    return names;
  }

  /// Video devices (index, name) in the output of `ffmpeg -f avfoundation -list_devices true -i ""`.
  static List<(int, String)> parseAvfoundationDevices(String log){
    final List<(int, String)> devices = <(int, String)>[];
    bool isVideoSection = false;
    final RegExp entry = RegExp(r'\[(\d+)\]\s+(.+?)\s*$');
    for(final String line in const LineSplitter().convert(log)){
      if(line.contains('AVFoundation video devices')){ isVideoSection = true; continue; }
      if(line.contains('AVFoundation audio devices')){ isVideoSection = false; continue; }
      if(!isVideoSection) continue;
      final String text = line.substring(line.indexOf(']') + 1); // after the "[AVFoundation indev @ 0x...]" prefix
      final RegExpMatch? match = entry.firstMatch(text);
      if(match != null) devices.add((int.parse(match.group(1)!), match.group(2)!));
    }
    return devices;
  }

  /// The ffmpeg arguments that open [device] on [os] ('windows', 'macos' or 'linux') and write [width] x [height]
  /// RGBA frames at [fps] to standard output.
  static List<String> argumentsFor(Video_Device device, { required String os, int width = 640, int height = 360, int fps = 30 }){
    final List<String> input = switch(os){
      'windows' => <String>[ '-f', 'dshow', '-rtbufsize', '64M', '-i', 'video=${device.input}' ],
      'macos' => <String>[ '-f', 'avfoundation', '-framerate', '30', '-i', '${device.input}:none' ],
      _ => <String>[ '-f', 'v4l2', '-i', device.input ],
    };
    return <String>[
      '-hide_banner', '-loglevel', 'error', '-nostdin',
      ...input,
      '-an',
      '-vf', 'scale=$width:$height:force_original_aspect_ratio=decrease,pad=$width:$height:(ow-iw)/2:(oh-ih)/2,fps=$fps',
      '-pix_fmt', 'rgba', '-f', 'rawvideo', 'pipe:1',
    ];
  }

  @override
  bool get isRunning => _process != null;

  @override
  Future<bool> start() async {
    if(isRunning) return true;
    if(!isSupported){ status = 'Desktop cameras need Windows, macOS or Linux'; return false; }
    final List<String> args = argumentsFor(device, os: Platform.operatingSystem, width: width, height: height, fps: fps);
    final Process process;
    try {
      process = await Process.start(executable, args);
    } catch (e) {
      status = 'ffmpeg was not found: install it and add it to the PATH to use webcams';
      return false;
    }
    _process = process;
    resetCounters();
    final Raw_Frame_Assembler assembler = Raw_Frame_Assembler(width * height * 4);
    _errors.clear();
    status = 'Opening ${device.name}';
    _stdout = process.stdout.listen((List<int> chunk){
      for(final Uint8List pixels in assembler.add(chunk)){
        if(!identical(_process, process)) return;
        emit(Video_Frame(width: width, height: height, rgba: pixels, index: nextIndex));
        status = device.name;
      }
    });
    _stderr = process.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen((String line){
      if(line.trim().isEmpty) return;
      _errors.add(line.trim());
      if(_errors.length > 6) _errors.removeAt(0);
    });
    unawaited(process.exitCode.then((int code){
      if(!identical(_process, process)) return; // stopped on purpose
      _process = null;
      status = (code == 0)? 'The camera stream ended' : 'The camera stopped: ${(_errors.isEmpty)? 'ffmpeg exit code $code' : _errors.last}';
    }));
    return true;
  }

  @override
  Future<void> stop() async {
    final Process? process = _process;
    _process = null;
    process?.kill();
    await _stdout?.cancel();
    await _stderr?.cancel();
    _stdout = null;
    _stderr = null;
    status = 'stopped';
  }

  Process? _process;
  StreamSubscription<List<int>>? _stdout;
  StreamSubscription<String>? _stderr;
  final List<String> _errors = <String>[];
}

// ------------ Test pattern ------------ //

/// An animated test card drawn in Dart: color bars swept by a bright band, a gray ramp with a bouncing ball and a
/// ring that pulses once a second, so anything built on a feed can be tried without a camera.
class Pattern_Video_Feed extends Video_Feed {
  Pattern_Video_Feed({ this.width = 320, this.height = 180, this.fps = 24 }) : super(Video_Device.pattern);

  final int width;
  final int height;
  final int fps;

  @override
  bool get isRunning => _timer != null;

  @override
  Future<bool> start() async {
    if(isRunning) return true;
    resetCounters();
    _clock..reset()..start();
    _timer = Timer.periodic(Duration(microseconds: 1000000 ~/ math.max(fps, 1)), (_){
      emit(Video_Frame(width: width, height: height, rgba: render(_clock.elapsedMicroseconds / 1e6, width, height), index: nextIndex));
    });
    status = 'Test pattern';
    return true;
  }

  @override
  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    _clock.stop();
    status = 'stopped';
  }

  /// One frame of the test card at [t] seconds.
  static Uint8List render(double t, int width, int height){
    if(width <= 0 || height <= 0) return Uint8List(0);
    final Uint8List out = Uint8List(width * height * 4);
    const List<int> bars = <int>[ 0xBFBFBF, 0xBFBF00, 0x00BFBF, 0x00BF00, 0xBF00BF, 0xBF0000, 0x0000BF ];
    final int split = (height * 2) ~/ 3;
    final double sweep = (t * 0.25) % 1.0; // a bright band crossing the bars every four seconds
    final double ballX = 0.5 + 0.42 * math.sin(t * 1.3), ballY = 0.5 + 0.35 * (2.0 * ((t * 0.9) % 1.0) - 1.0).abs();
    final double ringRadius = 0.12 + 0.05 * math.pow(math.cos(t * math.pi), 8).toDouble();
    final double aspect = width / height;
    for(int y = 0; y < height; y++){
      final double v = (y + 0.5) / height;
      for(int x = 0; x < width; x++){
        final double u = (x + 0.5) / width;
        int r, g, b;
        if(y < split){
          final int bar = math.min((u * bars.length).floor(), bars.length - 1);
          r = (bars[bar] >> 16) & 0xFF; g = (bars[bar] >> 8) & 0xFF; b = bars[bar] & 0xFF;
          final double d = (u - sweep).abs();
          final double glow = math.max(0.0, 1.0 - math.min(d, 1.0 - d) * 18.0);
          r = math.min(255, r + (glow * 64).round()); g = math.min(255, g + (glow * 64).round()); b = math.min(255, b + (glow * 64).round());
        } else {
          final int gray = (u * 255).round();
          r = gray; g = gray; b = gray;
          final double dx = (u - ballX) * aspect, dy = ((v - split / height) / (1.0 - split / height) - ballY) / aspect * 0.6;
          if(dx * dx + dy * dy < 0.004){ r = 255; g = 90; b = 40; }
        }
        final double cx = (u - 0.5) * aspect, cy = v - 0.4;
        final double ring = (math.sqrt(cx * cx + cy * cy) - ringRadius).abs();
        if(ring < 0.012){ r = 255; g = 255; b = 255; }
        final int o = (y * width + x) * 4;
        out[o] = r; out[o + 1] = g; out[o + 2] = b; out[o + 3] = 255;
      }
    }
    return out;
  }

  Timer? _timer;
  final Stopwatch _clock = Stopwatch();
}
