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
| `storage/file_storage.dart` | `File_Storage` | JSON documents and record lists on disk | all but web |
| `rem/circadian_tracker.dart` | `Circadian_Tracker` | Sunrise/sunset, date helpers, the user's rest phases (wake/sleep) | all |
| `rem/sleep_schedule.dart` | `Sleep_Schedule`, `Clock_Time`, `Rest_Phase` | Wake/bed times, phases of the user's day, schedule learned from activity | all |
| `rem/habit_tracker.dart` | `Habit_Tracker`, `Habit` | Habits and one-off reminders with check-ins, streaks and OS notifications | all but web |
| `storage/preference_store.dart` | `Preference_Store` | Typed user preferences/settings in one JSON file | all but web |
| `storage/memory_store.dart` | `Memory_Store` | Facts learned about the user, keyword recall, prompt summaries | all but web |
| `storage/notes_store.dart` | `Notes_Store`, `Note` | Notes, journal, mood check-ins and to-dos with #tags and search | all but web |
| `services/text/intent_parser.dart` | `Intent_Parser` | Offline "note: ...", "remind me to ... at 7pm every weekday", "quiz me on ...", "any news about ..." | all |
| `services/text/safety_screen.dart` | `Safety_Screen` | Conservative distress/crisis keyword screen and crisis-line text | all |
| `services/text/text_search.dart` | `Text_Search` | Keyword scoring and ranking used by the stores | all |
| `services/news_service.dart` | `News_Service` | Headlines from public RSS/Atom feeds, by topic, cached | all |
| `services/vision/object_spotter.dart` | `Object_Spotter` | Everyday concepts (toothbrush, healthy food, workspace, smile...) in camera frames | Android, iOS |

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
flutter_gemma 1.x only runs models through an engine package, so `flutter_gemma_litertlm` is included and registered for `.litertlm` models.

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

**Firebase**: call `Firebase.initializeApp(options: ...)` in the app before creating `Firebase_AI_Service`.

**Secrets**: pass Hugging Face tokens and API keys in from configuration (for example `--dart-define`), never as constants in source.

## Tests

`flutter test` runs the offline tests. The Ollama test runs against a real server:
`flutter test test/service_network_test.dart --dart-define=OLLAMA_URL=http://10.0.0.92:11434`.
