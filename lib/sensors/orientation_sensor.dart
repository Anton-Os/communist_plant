import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:sensors_plus/sensors_plus.dart';

export 'package:sensors_plus/sensors_plus.dart' show SensorInterval; // so apps can pick a sampling period

/// Which way the device is held, from the direction of gravity.
enum Device_Posture {
  faceUp,         // lying flat, screen up
  faceDown,       // lying flat, screen down
  portraitUp,     // upright, top of the device up
  portraitDown,   // upright, upside down
  landscapeLeft,  // on its side, top of the device pointing left (rotated 90° counterclockwise)
  landscapeRight, // on its side, top of the device pointing right (rotated 90° clockwise)
  tilted,         // somewhere in between
}

/// One orientation reading. Angles are in degrees.
///
/// Device axes (as Android defines them, and sensors_plus reports on iOS too): x points to the right edge,
/// y to the top edge and z out of the screen. Lying flat face up, the accelerometer reads about (0, 0, +9.8).
class Orientation_Reading {
  const Orientation_Reading({
    required this.x,
    required this.y,
    required this.z,
    required this.pitch,
    required this.roll,
    required this.tilt,
    required this.posture,
    required this.gForce,
    required this.time,
    this.heading,
  });

  /// Smoothed acceleration including gravity (m/s²), in device axes.
  final double x, y, z;
  /// Rotation around the x axis: 0 lying flat face up, +90 upright, -90 upright upside down, ±180 face down.
  final double pitch;
  /// Rotation around the y axis: 0 level, positive when the left edge is lower, -90 to +90.
  final double roll;
  /// Angle between the screen's normal and straight up: 0 flat face up, 90 upright, 180 face down.
  final double tilt;
  final Device_Posture posture;
  /// Total acceleration in g (about 1.0 at rest; well above it while being shaken or bumped).
  final double gForce;
  /// Compass heading, 0 - 360 (0 magnetic north, 90 east), tilt-compensated: where the top edge points while the device
  /// is mostly flat, and where the back camera points while it's mostly upright (as compass apps do).
  /// Null unless the compass is on and has a reading. Uncalibrated magnetometers drift; treat it as a rough heading.
  final double? heading;
  final DateTime time;

  /// Unit vector pointing down (the way things fall) in device axes: (0, 0, -1) lying flat face up, (0, -1, 0) held
  /// upright. Zero in free fall. Handy for games where tilting the device tilts the world's gravity.
  ({double x, double y, double z}) get gravity {
    final double norm = math.sqrt(x * x + y * y + z * z);
    if (norm < 1e-6) return (x: 0.0, y: 0.0, z: 0.0);
    return (x: -x / norm, y: -y / norm, z: -z / norm);
  }

  bool get isFlat => posture == Device_Posture.faceUp || posture == Device_Posture.faceDown;
  bool get isUpright => posture == Device_Posture.portraitUp || posture == Device_Posture.portraitDown;
  bool get isLandscape => posture == Device_Posture.landscapeLeft || posture == Device_Posture.landscapeRight;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'x': x, 'y': y, 'z': z, 'pitch': pitch, 'roll': roll, 'tilt': tilt, 'posture': posture.name, 'gForce': gForce,
    if (heading != null) 'heading': heading, 'time': time.toUtc().toIso8601String(),
  };

  @override
  String toString() => 'Orientation_Reading(${posture.name}, pitch ${pitch.toStringAsFixed(1)}°, roll ${roll.toStringAsFixed(1)}°'
      '${heading == null ? '' : ', heading ${heading!.toStringAsFixed(0)}°'})';
}

/// Spots shakes in a series of g-force readings: [hits] readings above [threshold] g within [window],
/// then quiet for [cooldown] so one shake isn't reported several times. Pure logic, no sensors.
class Shake_Detector {
  Shake_Detector({ this.threshold = 2.7, this.hits = 2, this.window = const Duration(milliseconds: 600), this.cooldown = const Duration(seconds: 1) });

  final double threshold;
  final int hits;
  final Duration window;
  final Duration cooldown;

  final List<DateTime> _peaks = <DateTime>[];
  DateTime? _lastShake;

  /// Feeds one reading; true when it completes a shake.
  bool add(double gForce, DateTime at) {
    if (_lastShake != null && at.difference(_lastShake!) < cooldown) return false;
    if (gForce < threshold) return false;
    _peaks.add(at);
    _peaks.removeWhere((t) => at.difference(t) > window);
    if (_peaks.length < hits) return false;
    _peaks.clear();
    _lastShake = at;
    return true;
  }

  void reset() { _peaks.clear(); _lastShake = null; }
}

/// Device orientation from the accelerometer (with gravity), via sensors_plus: pitch, roll, tilt, posture
/// (face up, portrait, landscape...), g-force and shakes, plus an optional tilt-compensated compass heading
/// from the magnetometer.
///
/// The sensors run only while something listens to [readings] or [shakes]; [read] grabs a single reading.
/// Android, iOS (add NSMotionUsageDescription to Info.plist) and web (no sampling rate, no compass).
class Orientation_Sensor {
  Orientation_Sensor({
    this.samplingPeriod = SensorInterval.uiInterval,
    this.smoothing = 0.25,
    this.useCompass = false,
    Shake_Detector? shakeDetector,
  }) : shakeDetector = shakeDetector ?? Shake_Detector() {
    _readings = StreamController<Orientation_Reading>.broadcast(onListen: _listenerAdded, onCancel: _listenerRemoved);
    _shakes = StreamController<DateTime>.broadcast(onListen: _listenerAdded, onCancel: _listenerRemoved);
  }

  /// How often the hardware is sampled (SensorInterval.normalInterval / uiInterval / gameInterval, or any Duration).
  final Duration samplingPeriod;
  /// Low-pass filter weight for each new sample, 0 - 1 (1 = no smoothing). Smoothing steadies the angles;
  /// g-force and shakes always use the raw values.
  final double smoothing;
  /// Also read the magnetometer for [Orientation_Reading.heading].
  final bool useCompass;
  final Shake_Detector shakeDetector;

  static bool get isSupported => kIsWeb || Platform.isAndroid || Platform.isIOS;

  /// A reading on every accelerometer sample.
  Stream<Orientation_Reading> get readings => _readings.stream;

  /// The time of each detected shake.
  Stream<DateTime> get shakes => _shakes.stream;

  /// The most recent reading, if the sensor has run.
  Orientation_Reading? get latest => _latest;

  /// The last sensor error (e.g. no accelerometer on this device), if any.
  Object? get error => _error;

  bool get isRunning => _accelSub != null;

  /// Waits for one reading (starting the sensor briefly if needed). Null on timeout or error.
  Future<Orientation_Reading?> read({ Duration timeout = const Duration(seconds: 2) }) async {
    if (!isSupported) return null;
    try {
      return await readings.first.timeout(timeout);
    } catch (e) {
      return null;
    }
  }

  void _listenerAdded() { if (!isRunning) _start(); }

  void _listenerRemoved() { if (!_readings.hasListener && !_shakes.hasListener) _stop(); }

  void _start() {
    if (!isSupported) return;
    _error = null;
    _gravity = null;
    _accelSub = accelerometerEventStream(samplingPeriod: samplingPeriod).listen(
      (AccelerometerEvent e) => _onAccel(e.x, e.y, e.z),
      onError: (Object e) {
        _error = e;
        print('Orientation_Sensor: accelerometer unavailable: $e');
        if (!_readings.isClosed) _readings.addError(e);
      },
    );
    if (useCompass && !kIsWeb) {
      _magSub = magnetometerEventStream(samplingPeriod: samplingPeriod).listen(
        (MagnetometerEvent e) => _magnet = <double>[ e.x, e.y, e.z ],
        onError: (Object e) { print('Orientation_Sensor: magnetometer unavailable: $e'); _magnet = null; },
      );
    }
  }

  void _stop() {
    _accelSub?.cancel();
    _magSub?.cancel();
    _accelSub = null;
    _magSub = null;
  }

  void _onAccel(double x, double y, double z) {
    final DateTime now = DateTime.now();
    final double gForce = math.sqrt(x * x + y * y + z * z) / standardGravity;
    if (shakeDetector.add(gForce, now) && !_shakes.isClosed) _shakes.add(now);

    final List<double>? previous = _gravity;
    final double a = smoothing.clamp(0.0, 1.0).toDouble();
    final List<double> g = (previous == null)
        ? <double>[ x, y, z ]
        : <double>[ previous[0] + a * (x - previous[0]), previous[1] + a * (y - previous[1]), previous[2] + a * (z - previous[2]) ];
    _gravity = g;

    final List<double>? m = _magnet;
    final Orientation_Reading reading = compute(g[0], g[1], g[2],
        magnet: (m == null) ? null : (x: m[0], y: m[1], z: m[2]), time: now, gForce: gForce);
    _latest = reading;
    if (!_readings.isClosed) _readings.add(reading);
  }

  void dispose() {
    _stop();
    _readings.close();
    _shakes.close();
  }

  // ------------ Math ------------ //

  static const double standardGravity = 9.80665;

  /// Degrees from flat within which a posture still counts (beyond it, the device is "tilted").
  static const double postureTolerance = 30.0;

  /// Orientation from a gravity vector (x, y, z in device axes) and, optionally, a magnetic field vector
  /// for the heading. Pure and synchronous, so it's easy to test.
  static Orientation_Reading compute(double x, double y, double z, { ({double x, double y, double z})? magnet, DateTime? time, double? gForce }) {
    final double norm = math.sqrt(x * x + y * y + z * z);
    final double pitch = _deg(math.atan2(y, z));
    final double roll = _deg(math.atan2(x, math.sqrt(y * y + z * z)));
    final double tilt = (norm == 0.0) ? 0.0 : _deg(math.acos((z / norm).clamp(-1.0, 1.0)));
    return Orientation_Reading(
      x: x, y: y, z: z,
      pitch: pitch,
      roll: roll,
      tilt: tilt,
      posture: postureOf(x, y, z),
      gForce: gForce ?? norm / standardGravity,
      heading: (magnet == null) ? null : headingOf(x, y, z, magnet.x, magnet.y, magnet.z),
      time: time ?? DateTime.now(),
    );
  }

  /// The posture whose axis lines up with gravity within [postureTolerance] degrees, else [Device_Posture.tilted].
  static Device_Posture postureOf(double x, double y, double z) {
    final double norm = math.sqrt(x * x + y * y + z * z);
    if (norm < 1e-6) return Device_Posture.tilted;
    final double cosLimit = math.cos(postureTolerance * math.pi / 180.0);
    if (z / norm >= cosLimit) return Device_Posture.faceUp;
    if (-z / norm >= cosLimit) return Device_Posture.faceDown;
    if (y / norm >= cosLimit) return Device_Posture.portraitUp;
    if (-y / norm >= cosLimit) return Device_Posture.portraitDown;
    if (x / norm >= cosLimit) return Device_Posture.landscapeLeft; // right edge up: top points left
    if (-x / norm >= cosLimit) return Device_Posture.landscapeRight;
    return Device_Posture.tilted;
  }

  /// Tilt-compensated heading (0 - 360, 0 = magnetic north, clockwise) from gravity (ax, ay, az) and the magnetic field
  /// (ex, ey, ez), built like Android's SensorManager.getRotationMatrix. It's the direction of the top edge while the
  /// device is within 45° of flat, otherwise of the back camera (the top edge points at the sky when upright).
  /// Null when the vectors are degenerate (free fall, or the field is parallel to gravity).
  static double? headingOf(double ax, double ay, double az, double ex, double ey, double ez) {
    double hx = ey * az - ez * ay;
    double hy = ez * ax - ex * az;
    double hz = ex * ay - ey * ax;
    final double normH = math.sqrt(hx * hx + hy * hy + hz * hz);
    final double normA = math.sqrt(ax * ax + ay * ay + az * az);
    if (normH < 0.1 || normA < 0.1) return null;
    hx /= normH; hy /= normH; hz /= normH;
    final double gx = ax / normA, gy = ay / normA, gz = az / normA;
    // H points east and M = gravity × H points to magnetic north, both in device axes;
    // the heading of a device direction v is atan2(H·v, M·v)
    final double my = gz * hx - gx * hz;
    final double mz = gx * hy - gy * hx;
    final bool mostlyFlat = gz.abs() >= math.cos(math.pi / 4.0);
    final double degrees = (mostlyFlat)
        ? _deg(math.atan2(hy, my))   // top edge: v = (0, 1, 0)
        : _deg(math.atan2(-hz, -mz)); // back camera: v = (0, 0, -1)
    return (degrees + 360.0) % 360.0;
  }

  static double _deg(double radians) => radians * 180.0 / math.pi;

  late final StreamController<Orientation_Reading> _readings;
  late final StreamController<DateTime> _shakes;
  StreamSubscription<AccelerometerEvent>? _accelSub;
  StreamSubscription<MagnetometerEvent>? _magSub;
  List<double>? _gravity;
  List<double>? _magnet;
  Orientation_Reading? _latest;
  Object? _error;
}
