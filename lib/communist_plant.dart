import 'package:communist_plant/services/text/dialogue.dart';
import 'package:communist_plant/services/notification_service.dart';
import 'package:communist_plant/services/web_search_service.dart';
import 'package:communist_plant/services/banter_service.dart';
import 'package:communist_plant/rem/circadian_tracker.dart';
import 'package:communist_plant/rem/habit_tracker.dart';
import 'package:communist_plant/rem/screen_size.dart';
import 'package:communist_plant/sensors/camera_sensor.dart';
import 'package:communist_plant/sensors/microphone_sensor.dart';
import 'package:communist_plant/sensors/orientation_sensor.dart';
import 'package:communist_plant/sensors/video_feed.dart';
import 'package:communist_plant/services/firebase_ai_service.dart';
import 'package:communist_plant/services/gemma_service.dart';
import 'package:communist_plant/services/vision/image_recognizer.dart';
import 'package:communist_plant/services/vision/object_spotter.dart';
import 'package:communist_plant/services/mlkit_vision.dart';
import 'package:communist_plant/services/ollama_service.dart';
import 'package:communist_plant/services/smart_reply_service.dart';
import 'package:communist_plant/storage/file_storage.dart';
import 'package:communist_plant/storage/memory_store.dart';
import 'package:communist_plant/storage/notes_store.dart';
import 'package:communist_plant/storage/preference_store.dart';
import 'package:communist_plant/services/multiplayer/lobby_beacon.dart';
import 'package:communist_plant/services/multiplayer/multiplayer_client.dart';
import 'package:communist_plant/services/multiplayer/multiplayer_server.dart';

// One import for everything: `import 'package:communist_plant/communist_plant.dart';`
export 'package:communist_plant/services/text/chat.dart';
export 'package:communist_plant/services/text/dialogue.dart';
export 'package:communist_plant/services/text/intent_parser.dart';
export 'package:communist_plant/services/text/safety_screen.dart';
export 'package:communist_plant/services/text/text_search.dart';
export 'package:communist_plant/services/vision/image_input.dart';
export 'package:communist_plant/services/notification_service.dart';
export 'package:communist_plant/services/web_search_service.dart';
export 'package:communist_plant/services/banter_service.dart';
export 'package:communist_plant/services/text/rich_text_format.dart';
export 'package:communist_plant/rem/circadian_tracker.dart';
export 'package:communist_plant/rem/sleep_schedule.dart';
export 'package:communist_plant/rem/habit_tracker.dart';
export 'package:communist_plant/rem/screen_size.dart';
export 'package:communist_plant/sensors/camera_sensor.dart';
export 'package:communist_plant/sensors/microphone_sensor.dart';
export 'package:communist_plant/sensors/orientation_sensor.dart';
export 'package:communist_plant/sensors/video_feed.dart';
export 'package:communist_plant/services/firebase_ai_service.dart';
export 'package:communist_plant/services/gemma_service.dart';
export 'package:communist_plant/services/vision/image_recognizer.dart';
export 'package:communist_plant/services/vision/object_spotter.dart';
export 'package:communist_plant/services/mlkit_vision.dart';
export 'package:communist_plant/services/ollama_service.dart';
export 'package:communist_plant/services/smart_reply_service.dart';
export 'package:communist_plant/storage/file_storage.dart';
export 'package:communist_plant/storage/memory_store.dart';
export 'package:communist_plant/storage/notes_store.dart';
export 'package:communist_plant/storage/preference_store.dart';
export 'package:communist_plant/services/multiplayer/multiplayer_protocol.dart';
export 'package:communist_plant/services/multiplayer/multiplayer_client.dart';
export 'package:communist_plant/services/multiplayer/multiplayer_server.dart';
export 'package:communist_plant/services/multiplayer/lobby_beacon.dart';

// Shared instances: the app creates the ones it needs at startup (all optional).

// ------------ Services Section ------------ //

Ollama_Service? olm_service = null;
// Firebase_AI_Service? fire_service = null;
Gemma_Service? gemma_service = null;
Smart_Reply_Service? smart_reply = null;
Dialogue_Service? dialogue_service = null; // routes chat through the backends above, in order
Web_Search_Service? websearch_service = null; // looks things up online and answers from what it finds
Banter_Service? banter_service = null; // agents chatting with each other through one model, until paused

// ------------ Vision Section ------------ //

ML_Vision? vision = null;
Image_Recognizer? image_recognizer = null;
Object_Spotter? object_spotter = null; // concepts (toothbrush, healthy food, workspace...) on top of image_recognizer

// ------------ Notifications Section ------------ //

Notification_Service? notification_service = null;

// ------------ Storage Section ------------ //

File_Storage? file_storage = null;
Preference_Store? preferences = null; // settings and the user's profile
Memory_Store? memory = null; // what's been learned about the user
Notes_Store? notes = null; // notes, journal, mood check-ins

// ------------ Sensors Section ------------ //

Camera_Sensor? camera_sensor = null;
Orientation_Sensor? orientation_sensor = null; // pitch / roll / posture / shakes (accelerometer), optional compass
Microphone_Sensor? microphone_sensor = null; // live 16-bit PCM audio stream, levels, voice activity
Video_Feed? video_feed = null; // live RGBA frames: a phone camera, a desktop webcam through ffmpeg, or the test pattern

// ------------ Multiplayer Section ------------ //

Multiplayer_Client? multiplayer_client = null; // the session (lobby) this device is in
Multiplayer_Server? multiplayer_server = null; // set while this device hosts a lobby for friends on the same Wi-Fi
Lobby_Beacon? lobby_beacon = null; // announces / finds lobbies on the local network

// ------------ Remaining Section ------------ //

Screen_Size? SS = null;
Circadian_Tracker? circadian = null; // sun + the user's sleep schedule (wake/sleep companions)
Habit_Tracker? habits = null; // habits, reminders, streaks
