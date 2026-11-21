import 'package:communist_plant/services/text/dialogue.dart';
import 'package:communist_plant/services/notification_service.dart';
import 'package:communist_plant/rem/circadian_tracker.dart';
import 'package:communist_plant/rem/screen_size.dart';
import 'package:communist_plant/sensors/camera_sensor.dart';
import 'package:communist_plant/services/firebase_ai_service.dart';
import 'package:communist_plant/services/gemma_service.dart';
import 'package:communist_plant/services/vision/image_recognizer.dart';
import 'package:communist_plant/services/mlkit_vision.dart';
import 'package:communist_plant/services/neural_tts.dart';
import 'package:communist_plant/services/ollama_service.dart';
import 'package:communist_plant/services/smart_reply_service.dart';
import 'package:communist_plant/storage/file_storage.dart';

// One import for everything: `import 'package:communist_plant/communist_plant.dart';`
export 'package:communist_plant/services/text/chat.dart';
export 'package:communist_plant/services/text/dialogue.dart';
export 'package:communist_plant/services/vision/image_input.dart';
export 'package:communist_plant/services/notification_service.dart';
export 'package:communist_plant/rem/circadian_tracker.dart';
export 'package:communist_plant/rem/screen_size.dart';
export 'package:communist_plant/sensors/camera_sensor.dart';
export 'package:communist_plant/services/firebase_ai_service.dart';
export 'package:communist_plant/services/gemma_service.dart';
export 'package:communist_plant/services/vision/image_recognizer.dart';
export 'package:communist_plant/services/mlkit_vision.dart';
export 'package:communist_plant/services/neural_tts.dart';
export 'package:communist_plant/services/ollama_service.dart';
export 'package:communist_plant/services/smart_reply_service.dart';
export 'package:communist_plant/storage/file_storage.dart';

// Shared instances: the app creates the ones it needs at startup (all optional).

// ------------ Services Section ------------ //

Ollama_Service? olm_service = null;
Firebase_AI_Service? fire_service = null;
Gemma_Service? gemma_service = null;
Smart_Reply_Service? smart_reply = null;
Dialogue_Service? dialogue_service = null; // routes chat through the backends above, in order
Neural_TTS? tts_service = null;

// ------------ Vision Section ------------ //

ML_Vision? vision = null;
Image_Recognizer? image_recognizer = null;

// ------------ Notifications Section ------------ //

Notification_Service? notification_service = null;

// ------------ Storage Section ------------ //

File_Storage? file_storage = null;

// ------------ Sensors Section ------------ //

Camera_Sensor? camera_sensor = null;

// ------------ Remaining Section ------------ //

Screen_Size? SS = null;
Circadian_Tracker? circadian = null;
