import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:communist_plant/communist_plant.dart';

/// Angles on a circle: 359.9 and 0.1 are 0.2 apart.
Matcher nearAngle(double expected, [ double tolerance = 0.5 ]) => predicate<double?>((actual) {
  if (actual == null) return false;
  final double d = (actual - expected).abs() % 360.0;
  return d <= tolerance || 360.0 - d <= tolerance;
}, 'within $tolerance° of $expected°');

void main() {
  const double g = 9.8;

  group('Orientation math', () {
    test('lying flat, upright, on its side, face down', () {
      final Orientation_Reading flat = Orientation_Sensor.compute(0, 0, g);
      expect(flat.posture, Device_Posture.faceUp);
      expect(flat.isFlat, isTrue);
      expect(flat.pitch, closeTo(0, 0.01));
      expect(flat.roll, closeTo(0, 0.01));
      expect(flat.tilt, closeTo(0, 0.01));
      expect(flat.gForce, closeTo(1.0, 0.01));

      final Orientation_Reading upright = Orientation_Sensor.compute(0, g, 0);
      expect(upright.posture, Device_Posture.portraitUp);
      expect(upright.pitch, closeTo(90, 0.01));
      expect(upright.tilt, closeTo(90, 0.01));

      expect(Orientation_Sensor.compute(0, -g, 0).posture, Device_Posture.portraitDown);
      expect(Orientation_Sensor.compute(g, 0, 0).posture, Device_Posture.landscapeLeft);
      expect(Orientation_Sensor.compute(g, 0, 0).roll, closeTo(90, 0.01));
      expect(Orientation_Sensor.compute(-g, 0, 0).posture, Device_Posture.landscapeRight);
      expect(Orientation_Sensor.compute(-g, 0, 0).roll, closeTo(-90, 0.01));

      final Orientation_Reading down = Orientation_Sensor.compute(0, 0, -g);
      expect(down.posture, Device_Posture.faceDown);
      expect(down.pitch.abs(), closeTo(180, 0.01));
      expect(down.tilt, closeTo(180, 0.01));
    });

    test('halfway between flat and upright is tilted', () {
      final Orientation_Reading r = Orientation_Sensor.compute(0, 6.93, 6.93);
      expect(r.pitch, closeTo(45, 0.1));
      expect(r.tilt, closeTo(45, 0.1));
      expect(r.posture, Device_Posture.tilted);
      expect(Orientation_Sensor.postureOf(0, 0, 0), Device_Posture.tilted); // free fall
    });

    test('compass heading lying flat follows the top edge', () {
      // Earth's field points north and down; flat face up, "down" is -z
      expect(Orientation_Sensor.headingOf(0, 0, g, 0, 20, -40), nearAngle(0));    // top edge north
      expect(Orientation_Sensor.headingOf(0, 0, g, -20, 0, -40), nearAngle(90));  // top edge east: north is to the left
      expect(Orientation_Sensor.headingOf(0, 0, g, 0, -20, -40), nearAngle(180));
      expect(Orientation_Sensor.headingOf(0, 0, g, 20, 0, -40), nearAngle(270));
    });

    test('compass heading held upright follows the back camera', () {
      // upright, "down" is -y; the back camera looks along -z
      expect(Orientation_Sensor.headingOf(0, g, 0, 0, -40, -20), nearAngle(0));   // camera faces north
      expect(Orientation_Sensor.headingOf(0, g, 0, -20, -40, 0), nearAngle(90));  // camera faces east
    });

    test('no heading without a usable field or gravity', () {
      expect(Orientation_Sensor.headingOf(0, 0, 0, 0, 20, -40), isNull);
      expect(Orientation_Sensor.headingOf(0, 0, g, 0, 0, -40), isNull); // field parallel to gravity
      expect(Orientation_Sensor.compute(0, 0, g).heading, isNull);
      expect(Orientation_Sensor.compute(0, 0, g, magnet: (x: 0, y: 20, z: -40)).heading, nearAngle(0));
    });
  });

  group('Shake_Detector', () {
    final DateTime t0 = DateTime(2026, 11, 30, 12);
    DateTime at(int ms) => t0.add(Duration(milliseconds: ms));

    test('two strong jolts close together are a shake, then it cools down', () {
      final Shake_Detector d = Shake_Detector(threshold: 2.7, hits: 2, window: const Duration(milliseconds: 600), cooldown: const Duration(seconds: 1));
      expect(d.add(1.0, at(0)), isFalse);
      expect(d.add(3.0, at(100)), isFalse);
      expect(d.add(3.2, at(300)), isTrue);
      expect(d.add(3.5, at(500)), isFalse); // cooling down
      expect(d.add(3.0, at(1500)), isFalse);
      expect(d.add(3.0, at(1600)), isTrue);
    });

    test('jolts too far apart are not a shake', () {
      final Shake_Detector d = Shake_Detector();
      expect(d.add(3.0, at(0)), isFalse);
      expect(d.add(3.0, at(900)), isFalse);
    });
  });

  group('Voice_Activity_Detector', () {
    test('switches on with loud audio and off after the hangover', () {
      final DateTime t0 = DateTime(2026, 11, 30, 12);
      final Voice_Activity_Detector v = Voice_Activity_Detector(thresholdDb: -42, hangover: const Duration(milliseconds: 700));
      expect(v.add(-70, t0), isFalse);
      expect(v.add(-30, t0.add(const Duration(milliseconds: 100))), isTrue);
      expect(v.add(-60, t0.add(const Duration(milliseconds: 400))), isTrue); // a pause between words
      expect(v.add(-60, t0.add(const Duration(milliseconds: 700))), isTrue);  // 600 ms since the last loud chunk
      expect(v.add(-60, t0.add(const Duration(milliseconds: 800))), isFalse); // 700 ms: the hangover is over
      expect(v.add(-30, t0.add(const Duration(milliseconds: 900))), isTrue);  // talking again
    });
  });

  group('PCM', () {
    test('bytes and samples convert both ways (little-endian)', () {
      final Uint8List bytes = Uint8List.fromList(<int>[ 0x01, 0x00, 0xFF, 0x7F, 0x00, 0x80, 0x07 ]); // odd trailing byte
      final Int16List samples = Pcm.toInt16(bytes);
      expect(samples, <int>[ 1, 32767, -32768 ]);
      expect(Pcm.fromInt16(samples), bytes.sublist(0, 6));
    });

    test('loudness', () {
      expect(Pcm.rms(Int16List.fromList(<int>[ 0, 0, 0 ])), 0.0);
      expect(Pcm.toDbfs(0.0), Pcm.silenceDb);
      expect(Pcm.toDbfs(1.0), closeTo(0.0, 0.001));
      expect(Pcm.toDbfs(0.5), closeTo(-6.02, 0.01));
      expect(Pcm.rms(Int16List.fromList(<int>[ 16384, -16384 ])), closeTo(0.5, 0.001));
      expect(Pcm.peak(Int16List.fromList(<int>[ 100, -32768, 5 ])), closeTo(1.0, 0.001));
    });

    test('chunks know their length and level', () {
      final Uint8List pcm = Pcm.fromInt16(Int16List.fromList(List<int>.filled(1600, 16384)));
      final Audio_Chunk chunk = Audio_Chunk(pcm, sampleRate: 16000, channels: 1, capturedAt: DateTime(2026));
      expect(chunk.frameCount, 1600);
      expect(chunk.duration, const Duration(milliseconds: 100));
      expect(chunk.dbfs, closeTo(-6.02, 0.01));
    });

    test('a clip becomes a valid WAV file', () {
      final Uint8List pcm = Uint8List(32000); // one second of 16 kHz mono silence
      final Audio_Clip clip = Audio_Clip(pcm, sampleRate: 16000, channels: 1);
      expect(clip.duration, const Duration(seconds: 1));
      final Uint8List wav = clip.toWav();
      final ByteData h = ByteData.sublistView(wav);
      expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
      expect(h.getUint32(4, Endian.little), 36 + 32000);
      expect(String.fromCharCodes(wav.sublist(8, 16)), 'WAVEfmt ');
      expect(h.getUint16(20, Endian.little), 1); // PCM
      expect(h.getUint16(22, Endian.little), 1); // mono
      expect(h.getUint32(24, Endian.little), 16000);
      expect(h.getUint32(28, Endian.little), 32000); // byte rate
      expect(h.getUint16(34, Endian.little), 16);
      expect(String.fromCharCodes(wav.sublist(36, 40)), 'data');
      expect(h.getUint32(40, Endian.little), 32000);
      expect(wav.length, 44 + 32000);
    });
  });
}
