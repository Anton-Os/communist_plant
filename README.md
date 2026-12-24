# communist_plant

Reusable Flutter building blocks for AI, sensors, notifications and storage. Import everything with:

```dart
import 'package:communist_plant/communist_plant.dart';
```

| Module | Class | What it does | Platforms |
|---|---|---|---|
| `ai/chat.dart` | `Chat_Message`, `Chat_Backend` | Shared message type and interface every chat backend implements | all |
| `ai/dialogue.dart` | `Dialogue_Service`, `Dialogue` | Fallback routing across backends; conversations with memory | all |
| `ai/image_input.dart` | `Image_Input` | One image type for bytes, files, camera frames and `dart:ui` images | all but web |
| `services/ollama_service.dart` | `Ollama_Service` | Ollama server chat, streaming, vision models | all |
| `services/firebase_ai_service.dart` | `Firebase_AI_Service` | Gemini chat + image understanding, Imagen image generation | Firebase platforms |
| `services/gemma_service.dart` | `Gemma_Service` | On-device Gemma 4 (offline after a ~2.5 GB download) | Android, iOS, desktop |
| `services/smart_reply_service.dart` | `Smart_Reply_Service` | ML Kit canned replies, an instant offline last resort | Android, iOS |
| `services/mlkit_vision.dart` | `ML_Vision` | On-device labels, objects, text (OCR), faces | Android, iOS |
| `services/image_recognizer.dart` | `Image_Recognizer` | ML Kit + a vision model to caption images | Android, iOS |
| `services/neural_tts.dart` | `Neural_TTS` | On-device neural text-to-speech | Android |
| `notifications/notification_service.dart` | `Notification_Service` | Local notifications: now, once, daily, weekly, monthly, every N minutes | Android, iOS, macOS |
| `sensors/camera_sensor.dart` | `Camera_Sensor` | Camera preview and frames | Android, iOS |
| `sensors/orientation_sensor.dart` | `Orientation_Sensor` | Pitch, roll, tilt, posture, g-force, shakes, optional compass heading | Android, iOS, web |
| `sensors/microphone_sensor.dart` | `Microphone_Sensor` | Live 16-bit PCM audio stream, dBFS levels, voice activity, WAV clips | Android, iOS, macOS, Windows, Linux, web |
| `sensors/video_feed.dart` | `Video_Feed`, `Video_Frame` | Live RGBA video: phone cameras, desktop webcams (through ffmpeg), an animated test pattern | Android, iOS, Windows, macOS, Linux |
| `storage/file_storage.dart` | `File_Storage` | JSON documents and record lists on disk | all but web |
| `rem/circadian_tracker.dart` | `Circadian_Tracker` | Sunrise/sunset, date helpers, the user's rest phases (wake/sleep) | all |
| `rem/sleep_schedule.dart` | `Sleep_Schedule`, `Clock_Time`, `Rest_Phase` | Wake/bed times, phases of the user's day, schedule learned from activity | all |
| `rem/habit_tracker.dart` | `Habit_Tracker`, `Habit` | Habits and one-off reminders with check-ins, streaks and OS notifications | all but web |
| `storage/preference_store.dart` | `Preference_Store` | Typed user preferences/settings in one JSON file | all but web |
| `storage/memory_store.dart` | `Memory_Store` | Facts learned about the user, keyword recall, prompt summaries | all but web |
| `storage/notes_store.dart` | `Notes_Store`, `Note` | Notes, journal, mood check-ins and to-dos with #tags and search | all but web |
| `services/text/intent_parser.dart` | `Intent_Parser` | Offline "note: ...", "remind me to ... at 7pm every weekday", "quiz me on ...", "any news about ...", "look up ..." | all |
| `services/text/safety_screen.dart` | `Safety_Screen` | Conservative distress/crisis keyword screen and crisis-line text | all |
| `services/text/text_search.dart` | `Text_Search` | Keyword scoring and ranking used by the stores | all |
| `services/web_search_service.dart` | `Web_Search_Service`, `Web_Result`, `Web_Answer` | Looks things up online (DuckDuckGo, Wikipedia, Google News; optional Brave / SearXNG), reads pages, answers questions with cited links, news by topic | all |
| `services/banter_service.dart` | `Banter_Service`, `Banter_Agent` | Two or more agents on one model talking to each other until paused, each with private knowledge | all |
| `services/text/rich_text_format.dart` | `Rich_Text_Format`, `Rich_Block`, `Rich_Span` | Parses the light Markdown models write (bullets, **bold**, links...), plain/condensed versions | all |
| `services/vision/object_spotter.dart` | `Object_Spotter` | Everyday concepts (toothbrush, healthy food, workspace, smile...) in camera frames | Android, iOS |
| `multiplayer/multiplayer_server.dart` | `Multiplayer_Server` | WebSocket lobby server: 6-character codes, relayed positions/state, chat, host hand-over | all but web |
| `multiplayer/multiplayer_client.dart` | `Multiplayer_Client` | Create or join a lobby, send state and chat, live events | all but web |
| `multiplayer/lobby_beacon.dart` | `Lobby_Beacon`, `Lobby_Advert` | Finds lobbies on the same Wi-Fi (UDP broadcast, best effort), lists this device's LAN addresses | all but web |
| `multiplayer/multiplayer_protocol.dart` | `Player_Info`, `Session_Info`, `Chat_Line`, `Message_Type` | The JSON messages, session codes and server addresses | all |

## Conversations

Every chat backend answers the same call, so they can be swapped or chained:

```dart
olm_service = Ollama_Service(baseUrl: 'http://10.0.0.92:11434', modelName: 'qwen3');
fire_service = Firebase_AI_Service(); // after Firebase.initializeApp(...)
smart_reply = Smart_Reply_Service();

// Home server first, the cloud when it's unreachable, canned replies as a last resort.
dialogue_service = Dialogue_Service([olm_service!, fire_service!, smart_reply!]);

final String? answer = await dialogue_service!.reply(
  [Chat_Message.user('What should I do today?')],
  system: 'You are a cheerful companion. Answer in one sentence.',
);

// A conversation that remembers what was said (save it with File_Storage via toJson/fromJson):
final chat = Dialogue(dialogue_service!, system: 'You are a ghost who remembers everything.');
await chat.say('I had pizza for lunch.');
await for (final chunk in chat.sayStream('What did I eat?')) stdout.write(chunk);
```

Backends never throw from `reply`: they return null, and `Dialogue_Service` moves on to the next one (also after `timeout`).
Messages with `images` only go to backends whose `supportsImages` is true (Gemini, vision models on Ollama, Gemma with `supportImage: true`).

`Gemma_Service` downloads its model on first use (`autoInstall: true`); show `downloadProgress` while it runs.
`flutter_edge_ai` only runs models through an engine package, so `flutter_edge_ai_litertlm` is included and registered for `.litertlm` models.

## Looking things up online

```dart
websearch_service = Web_Search_Service(); // DuckDuckGo + Wikipedia + Instant Answers, no keys
// optional: websearch_service!.providers.add(Brave_Search_Provider('KEY')); or SearXNG_Provider('http://10.0.0.92:8888')

final List<Web_Result> hits = await websearch_service!.search('tallest building in Chicago');
final List<Web_Result> stories = await websearch_service!.news(topics: ['space', 'tech']); // or news() for top headlines

// Searches, reads the best pages, and has a model answer in its own voice with Markdown links to its sources
// (links to anything that isn't a source are removed). Without a model, the answer is the top results.
final Web_Answer answer = await websearch_service!.answer('Who won the game last night?',
    model: dialogue_service, system: 'You are a cheerful companion.', news: true, maxWords: 80);
print(answer.text);    // "The **Bears** won 24-17 ([ESPN](https://...)) ..."
print(answer.sources); // the pages it used

final String? query = Intent_Parser.parseSearchQuery('look up how tall the Willis Tower is'); // "how tall the Willis Tower is"
final bool timely = Intent_Parser.isTimelyQuestion("what's the weather today?");          // true: worth a lookup
```

## Agents talking to each other

```dart
banter_service = Banter_Service(dialogue_service!, // everyone shares one model; turns run one at a time
  agents: [
    Banter_Agent(id: 'ghost', name: 'the Ghost', persona: 'A spooky, forgetful-proof ghost.', knowledge: '- Flossed 12 days in a row'),
    Banter_Agent(id: 'angel', name: 'the Angel', persona: 'A warm, encouraging angel.'),
  ],
  topic: 'what the user has been up to',
  pacing: (line) => Duration(seconds: 3 + line.text.length ~/ 20), // time to read each line
);
banter_service!.lines.listen((line) => print('${line.name}: ${line.text}'));
banter_service!.thinking.listen((agent) => showThoughtBubble(agent)); // who's waiting on the model
banter_service!.start();
banter_service!.pause();  // e.g. when the user is back: a line still being written is dropped
banter_service!.resume();
```

Each agent sees its own lines as the assistant and the others' as "Name: line", plus its private `knowledge`.
Someone addressed by name answers next, otherwise whoever has been quiet longest. `maxTurns` pauses on its own.

## Formatting replies

```dart
final blocks = Rich_Text_Format.parse(reply);     // paragraphs, bullets, numbered items, headings, quotes
for (final block in blocks) for (final span in block.spans) print('${span.text} bold=${span.bold} link=${span.link}');
Rich_Text_Format.toPlain(reply);                  // for text-to-speech
Rich_Text_Format.condense(reply, maxChars: 120);  // one short line for a small bubble
```

## Recognizing images

```dart
image_recognizer = Image_Recognizer(describer: fire_service); // or a Gemma/Ollama vision model, or a Dialogue_Service

final frame = await camera_sensor!.fetchFrame();
final result = await image_recognizer!.recognize(Image_Input.frame(frame!));
print(result.caption);              // "A dog catching a frisbee in a park."
print(result.analysis.labels);      // [Dog (94%), Grass (88%), ...]
print(result.analysis.text);        // text found in the picture
print(result.analysis.faces.length);
```

Without a describer (or offline), the caption is built from ML Kit's on-device findings.
`ML_Vision` can also be used alone: `labelImage`, `detectObjects`, `readText`, `detectFaces`, `analyze`.

## The user's day, habits and memory

```dart
file_storage = File_Storage(folderName: 'my_app');
preferences = Preference_Store(file_storage!)..load();
memory = Memory_Store(file_storage!)..load();
notes = Notes_Store(file_storage!)..load();
habits = Habit_Tracker(file_storage!, notifications: notification_service,
    reminderText: (h) => (title: 'Ghost says...', body: 'Time to ${h.name.toLowerCase()}'))..load();

// Companions follow the user's day: asleep at night, waking up in the morning, winding down before bed.
circadian = Circadian_Tracker()
  ..sleepSchedule = Sleep_Schedule(wake: Clock_Time(7, 30), bed: Clock_Time(23), weekendWake: Clock_Time(9))
  ..onRestPhaseChanged = (Rest_Phase phase) => print('now $phase');
await circadian!.startTracking(requestPermission: false); // no location needed for rest phases
circadian!.recordActivity(); // call when the user is active; without a schedule one is learned after ~3 days

// Plain-language requests, no model needed:
final Reminder_Intent? r = Intent_Parser.parseReminder('remind me to stretch every weekday at 3pm');
if (r != null) await habits!.add(r.task, days: r.days, remindAt: r.time);
final String? text = Intent_Parser.parseNote('note: the wifi password is on the router');
if (text != null) await notes!.add(text);

// Before a persona answers anything personal:
final Safety_Check check = Safety_Screen.check(userMessage);
if (check.isCrisis) show(Safety_Screen.crisisMessage(countryCode: 'US'));

// What's relevant to tell a model about the user:
final String context = memory!.summary(query: userMessage);
```

`Safety_Screen` is a conservative keyword screen, not a classifier: use it to change behavior (supportive tone, crisis
resources, keep teasing personas out of it), never as the only safeguard, and keep `crisisLine` numbers current.

## Spotting things on camera

```dart
object_spotter = Object_Spotter(recognizer: image_recognizer);
final Spot_Result seen = await object_spotter!.spot(Image_Input.frame(frame!));
if (seen.matches('toothbrush')) await habits!.checkIn(brushTeeth);
print(seen.best);       // "healthy_food"
print(seen.isSmiling);  // from ML Kit face classification
```

## Orientation and the microphone

```dart
orientation_sensor = Orientation_Sensor(useCompass: true); // samplingPeriod: SensorInterval.gameInterval for faster updates
final sub = orientation_sensor!.readings.listen((r) {
  print('${r.posture.name}: pitch ${r.pitch}, roll ${r.roll}, heading ${r.heading}');
});
orientation_sensor!.shakes.listen((_) => print('shaken!'));
final Orientation_Reading? now = await orientation_sensor!.read(); // a single reading
await sub.cancel(); // sensors stop when nothing is listening

microphone_sensor = Microphone_Sensor(sampleRate: 16000, noiseSuppress: true);
if (await microphone_sensor!.start()) {
  microphone_sensor!.audioStream.listen((Audio_Chunk chunk) => sendToSpeechModel(chunk.bytes)); // 16-bit LE PCM
  microphone_sensor!.levels.listen((dbfs) => meter.value = dbfs);
  microphone_sensor!.voiceActivity.listen((talking) => print(talking ? 'listening...' : 'quiet'));
}
await microphone_sensor!.stop();
final Audio_Clip? clip = await microphone_sensor!.recordFor(const Duration(seconds: 5));
await File(path).writeAsBytes(clip!.toWav());
```

Only one thing can use the microphone at a time, so stop `Microphone_Sensor` before `speech_to_text` listens (and the
other way round). The shake detector, voice-activity detector, PCM/WAV helpers and orientation math (`Orientation_Sensor.compute`,
`headingOf`, `postureOf`) are pure Dart and unit-tested.

`Orientation_Reading.gravity` is the unit vector things fall along in device axes ((0, 0, -1) lying flat face up), for
games where tilting the device tilts the world.

## Live video

```dart
final List<Video_Device> devices = await Video_Feed.listDevices(); // cameras or webcams, then the test pattern
video_feed = Video_Feed.open(devices.first, maxWidth: 640);
// a phone camera only runs while its preview is on screen: put this widget somewhere (a small corner tile is enough)
final Widget? preview = video_feed!.buildPreview();
if (await video_feed!.start()) {
  video_feed!.frames.listen((Video_Frame frame) {
    final Uint32List argb = frame.toArgb(mirror: frame.isMirrored); // or frame.rgba, rows top to bottom
    print('${frame.width}x${frame.height} at ${video_feed!.framesPerSecond.toStringAsFixed(1)} fps');
  });
} else {
  print(video_feed!.status); // why it couldn't start
}
await video_feed!.dispose();
```

- **Phones** (`Camera_Video_Feed`): wraps `Camera_Sensor`. Frames are still captures decoded to RGBA, so expect a few to a
  dozen frames a second depending on the phone; a capture that is still running skips the next tick.
- **Desktops** (`Ffmpeg_Video_Feed`): webcams through an `ffmpeg` executable on the PATH (or pass its path): DirectShow on
  Windows, AVFoundation on macOS (screens are listed too), Video4Linux2 on Linux. ffmpeg scales and letterboxes the camera
  to the size you ask for (640 x 360 by default) and streams raw RGBA into the app. Without ffmpeg `listDevices` simply
  returns no webcams. A sandboxed macOS app can't start other programs, and macOS asks for camera access for the app.
- **Test pattern** (`Pattern_Video_Feed`): color bars, a gray ramp, a bouncing ball and a pulsing ring drawn in Dart.

The device-list parsers, the raw frame assembler, frame conversions (`toArgb`, `scaledTo`, `average`) and the frame-rate
meter are pure Dart and unit-tested.

## Notifications

```dart
notification_service = Notification_Service(onTap: (payload) => print('opened from $payload'));
await notification_service!.requestPermission();

await notification_service!.show('Hello', 'Shown right now');
await notification_service!.scheduleAt(DateTime.now().add(const Duration(hours: 1)), 'Later', 'One hour on');
final int id = await notification_service!.scheduleDaily(9, 0, 'Good morning', 'Your companions miss you');
await notification_service!.scheduleWeekly(DateTime.friday, 17, 30, 'Weekend!', 'Time to play');
await notification_service!.repeatEvery(const Duration(hours: 2), 'Stretch', 'Take a short break');
await notification_service!.cancel(id);
```

Scheduled notifications are kept by the OS, so they fire when the app is closed. These are local notifications;
messages sent from a server would need Firebase Cloud Messaging.

## Multiplayer lobbies

Friends play together in sessions ("lobbies") on a small WebSocket server. The server is pure Dart, so it runs either
on a PC or home server on the same network, or inside the app on the host's phone:

```bash
dart run communist_plant:multiplayer_server --port 8787          # on a PC / home server (Ctrl+C stops it)
dart compile exe bin/multiplayer_server.dart -o lobby_server   # or as a standalone binary
```

```dart
// Host on this phone (friends on the same Wi-Fi connect to its address), or use '10.0.0.92:8787' for a home server.
multiplayer_server = Multiplayer_Server();
final int port = await multiplayer_server!.start();
final String here = '${(await Lobby_Beacon.localAddresses()).first}:$port';

multiplayer_client = Multiplayer_Client();
multiplayer_client!.events.listen((Multiplayer_Event e) {
  switch (e.kind) {
    case Multiplayer_Event_Kind.joined: print('${e.player!.name} came in');
    case Multiplayer_Event_Kind.state: moveRemoteAvatar(e.playerId!, e.state!); // whatever your app sends
    case Multiplayer_Event_Kind.chat: print('${e.chat!.name}: ${e.chat!.text}');
    case Multiplayer_Event_Kind.disconnected: print(e.message); // lost connection, kicked, or the lobby closed
    default: break;
  }
});
final Session_Info lobby = await multiplayer_client!.create(here, Player_Info(name: 'Sam', look: {'avatar': 'Boy'}));
print('Invite code: ${lobby.code}');   // a friend: await client.join(here, 'K7M2QX', Player_Info(name: 'Alex'))
multiplayer_client!.sendState({'x': 4.5, 'y': 7.2, 'pose': 'RWalk'}); // relayed to everyone else
multiplayer_client!.chat('hi!');
await multiplayer_client!.leave();

// Nearby lobbies without typing an address (UDP broadcast on port 8788; best effort):
lobby_beacon = Lobby_Beacon(app: 'my_app');
await lobby_beacon!.advertise(Lobby_Advert(code: lobby.code, hostName: 'Sam', port: port));
lobby_beacon!.discover().listen((List<Lobby_Advert> nearby) => print(nearby.map((l) => l.serverAddress)));
```

* Codes are 6 characters without look-alikes (no I, O, 0 or 1) and are typed case-insensitively.
* `Player_Info.look` and the `state` you send are yours to define; the server just relays them. Newcomers get
  everyone's last state when they join, and when the host leaves, whoever has been there longest takes over.
* The host can `start(activity)` (everyone gets a `started` event) and `kick(playerId)`; anyone can `setReady`.
* Limits: 8 players per lobby by default (`maxPlayers`), 280-character chat lines, 30 state updates a second per player.
* Plain `ws://` on a local network; for anything over the internet put the server behind TLS (`wss://`) and add your own
  sign-in. Sessions live in memory only.
* Android needs the INTERNET permission. iOS asks for local network access (`NSLocalNetworkUsageDescription`);
  `Lobby_Beacon` broadcasts on iOS need Apple's multicast entitlement, so always offer joining by code too.

## App setup

**Android** (`android/app/build.gradle.kts`): minSdk 26 (ML Kit), compileSdk 36 or higher, and core library desugaring
(required by flutter_local_notifications):

```kotlin
android {
    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}
dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}
```

`AndroidManifest.xml`, inside `<manifest>`:

```xml
<uses-permission android:name="android.permission.INTERNET"/>
<uses-permission android:name="android.permission.POST_NOTIFICATIONS"/>
<uses-permission android:name="android.permission.RECEIVE_BOOT_COMPLETED"/>
<!-- optional, for notifications at the exact minute: <uses-permission android:name="android.permission.SCHEDULE_EXACT_ALARM"/> -->
```

and inside `<application>`:

```xml
<receiver android:exported="false" android:name="com.dexterous.flutterlocalnotifications.ScheduledNotificationReceiver" />
<receiver android:exported="false" android:name="com.dexterous.flutterlocalnotifications.ScheduledNotificationBootReceiver">
    <intent-filter>
        <action android:name="android.intent.action.BOOT_COMPLETED"/>
        <action android:name="android.intent.action.MY_PACKAGE_REPLACED"/>
        <action android:name="android.intent.action.QUICKBOOT_POWERON" />
        <action android:name="com.htc.intent.action.QUICKBOOT_POWERON"/>
    </intent-filter>
</receiver>
```

An Ollama server on the local network over plain HTTP also needs `android:usesCleartextTraffic="true"` on `<application>` (or a network security config).

**iOS**: set `UNUserNotificationCenter.current().delegate` in the AppDelegate to show notifications while the app is open
(see the flutter_local_notifications README), and add `NSCameraUsageDescription` for the camera, `NSMicrophoneUsageDescription`
for the microphone and `NSMotionUsageDescription` for orientation (sensors_plus crashes on iOS without it).

**Microphone on Android**: `<uses-permission android:name="android.permission.RECORD_AUDIO"/>` in `AndroidManifest.xml`.
**Microphone on macOS**: the `com.apple.security.device.audio-input` entitlement.

**Android build**: sensors_plus 7.x declares Android Gradle Plugin 8.12.1+ (Gradle 8.13+, Kotlin 2.2.0). `record` is kept on
6.x because 7.x requires AGP 9.

**Windows build**: geolocator must stay on 10.x or newer. geolocator 9.x resolves geolocator_windows 0.1.x, which fails to
compile with Visual Studio 2026 (it passes the deprecated `/await` flag under `/WX`).

**Firebase**: call `Firebase.initializeApp(options: ...)` in the app before creating `Firebase_AI_Service`.

**Secrets**: pass Hugging Face tokens and API keys in from configuration (for example `--dart-define`), never as constants in source.

## Tests

`flutter test` runs the offline tests (`test/multiplayer_test.dart` starts a real lobby server on a free local port). The Ollama test runs against a real server:
`flutter test test/service_network_test.dart --dart-define=OLLAMA_URL=http://10.0.0.92:11434`.
