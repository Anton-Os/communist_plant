import 'package:flutter_test/flutter_test.dart';

import 'package:communist_plant/services/ollama_service.dart';

/// Talks to a real Ollama server: set OLLAMA_URL to run it, e.g.
/// `flutter test test/service_network_test.dart --dart-define=OLLAMA_URL=http://10.0.0.92:11434`
void main() {
  const String url = String.fromEnvironment('OLLAMA_URL');

  test('asks ollama for a reply', () async {
    final Ollama_Service ollama = Ollama_Service(baseUrl: url);
    expect(await ollama.ready, isTrue, reason: 'Ollama server at $url is unreachable');
    final String? reply = await ollama.promptToTxt('Say hello in five words or fewer.');
    expect(reply, isNotNull);
    expect(reply!.contains('<think>'), isFalse);
    await ollama.dispose();
  }, skip: url.isEmpty ? 'set --dart-define=OLLAMA_URL=http://host:11434 to run' : false, timeout: const Timeout(Duration(minutes: 2)));
}
