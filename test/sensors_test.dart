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

    test('gravity points the way things fall', () {
      final flat = Orientation_Sensor.compute(0, 0, g).gravity;
      expect(flat.x, closeTo(0, 1e-9));
      expect(flat.z, closeTo(-1, 1e-9));
      final upright = Orientation_Sensor.compute(0, g, 0).gravity;
      expect(upright.y, closeTo(-1, 1e-9));
      final tilted = Orientation_Sensor.compute(3, 4, 0).gravity;
      expect(tilted.x, closeTo(-0.6, 1e-9));
      expect(tilted.y, closeTo(-0.8, 1e-9));
      expect(Orientation_Sensor.compute(0, 0, 0).gravity.z, 0.0); // free fall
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

  group('Video feeds', () {
    test('DirectShow device lists, current and older ffmpeg', () {
      const current = '[dshow @ 01] "Integrated Camera" (video)\n'
          '[dshow @ 01]   Alternative name "@device_pnp_usb"\n'
          '[dshow @ 01] "OBS Virtual Camera" (none)\n'
          '[dshow @ 01] "Microphone Array (Realtek(R) Audio)" (audio)\n'
          '[dshow @ 01] "Logi C920" (video)';
      expect(Ffmpeg_Video_Feed.parseDshowDevices(current), <String>['Integrated Camera', 'Logi C920']);
      const older = '[dshow @ 01] DirectShow video devices (some may be both video and audio devices)\n'
          '[dshow @ 01]  "USB2.0 HD UVC WebCam"\n'
          '[dshow @ 01]     Alternative name "@device_pnp_x"\n'
          '[dshow @ 01] DirectShow audio devices\n'
          '[dshow @ 01]  "Microphone (Realtek)"';
      expect(Ffmpeg_Video_Feed.parseDshowDevices(older), <String>['USB2.0 HD UVC WebCam']);
    });

    test('AVFoundation device lists keep their indices', () {
      const log = '[AVFoundation indev @ 0x7f8] AVFoundation video devices:\n'
          '[AVFoundation indev @ 0x7f8] [0] FaceTime HD Camera\n'
          '[AVFoundation indev @ 0x7f8] [1] Capture screen 0\n'
          '[AVFoundation indev @ 0x7f8] AVFoundation audio devices:\n'
          '[AVFoundation indev @ 0x7f8] [0] MacBook Pro Microphone';
      final devices = Ffmpeg_Video_Feed.parseAvfoundationDevices(log);
      expect(devices.length, 2);
      expect(devices.first.$1, 0);
      expect(devices.first.$2, 'FaceTime HD Camera');
    });

    test('ffmpeg arguments open the camera and write raw RGBA', () {
      const cam = Video_Device('Logi C920', VIDEO_Kind.Desktop, input: 'Logi C920');
      final args = Ffmpeg_Video_Feed.argumentsFor(cam, os: 'windows', width: 320, height: 180, fps: 15);
      expect(args, containsAllInOrder(<String>['-f', 'dshow', '-i', 'video=Logi C920', '-pix_fmt', 'rgba', '-f', 'rawvideo', 'pipe:1']));
      expect(Ffmpeg_Video_Feed.argumentsFor(const Video_Device('cam', VIDEO_Kind.Desktop, input: '/dev/video0'), os: 'linux'), contains('/dev/video0'));
      expect(Ffmpeg_Video_Feed.argumentsFor(const Video_Device('cam', VIDEO_Kind.Desktop, input: '0'), os: 'macos'), contains('0:none'));
    });

    test('raw video is cut into whole frames', () {
      final assembler = Raw_Frame_Assembler(10);
      expect(assembler.add(List<int>.generate(7, (i) => i)), isEmpty);
      expect(assembler.pending, 7);
      final frames = assembler.add(List<int>.generate(15, (i) => 7 + i));
      expect(frames.length, 2);
      expect(frames[0], List<int>.generate(10, (i) => i));
      expect(frames[1].first, 10);
      expect(assembler.pending, 2);
    });

    test('frames convert, mirror, scale and average', () {
      final rgba = Pattern_Video_Feed.render(1.0, 64, 36);
      expect(rgba.length, 64 * 36 * 4);
      final frame = Video_Frame(width: 64, height: 36, rgba: rgba);
      expect(frame.isValid, isTrue);
      expect(frame.aspect, closeTo(16 / 9, 1e-9));
      final argb = frame.toArgb();
      expect(argb[0], 0xFF000000 | (rgba[0] << 16) | (rgba[1] << 8) | rgba[2]);
      expect(frame.toArgb(mirror: true)[63], argb[0]);
      final small = frame.scaledTo(16);
      expect(small.width, 16);
      expect(small.height, 9);
      expect(frame.scaledTo(100), same(frame));
      final avg = frame.average();
      expect(avg.r, inInclusiveRange(0.0, 1.0));
    });

    test('frame rate over a sliding window', () {
      final meter = Frame_Rate_Meter();
      final t0 = DateTime(2026);
      for (int i = 0; i < 31; i++) meter.add(t0.add(Duration(milliseconds: i * 40)));
      expect(meter.framesPerSecond, closeTo(25.0, 0.01));
    });

    test('the test pattern feed delivers frames', () async {
      final feed = Pattern_Video_Feed(width: 32, height: 18, fps: 50);
      final first = feed.frames.first;
      expect(await feed.start(), isTrue);
      final frame = await first.timeout(const Duration(seconds: 2));
      expect(frame.width, 32);
      expect(feed.latest, isNotNull);
      await feed.dispose();
      expect(feed.isRunning, isFalse);
    });

    test('opening a device picks its feed', () {
      expect(Video_Feed.open(Video_Device.pattern), isA<Pattern_Video_Feed>());
      expect(Video_Feed.open(const Video_Device('cam', VIDEO_Kind.Desktop, input: '/dev/video0')), isA<Ffmpeg_Video_Feed>());
    });
  });
}
