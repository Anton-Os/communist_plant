import 'dart:async';
import 'dart:math' as math;

import 'package:communist_plant/services/text/chat.dart';

/// One participant in a [Banter_Service] conversation.
class Banter_Agent {
  Banter_Agent({ required this.id, required this.name, required this.persona, this.knowledge = '', this.backend, this.weight = 1.0 });

  /// Stable id ("ghost").
  final String id;
  /// How the others address this agent ("the Ghost").
  final String name;
  /// Who they are and how they talk (their system prompt).
  String persona;
  /// What only this agent knows, given to this agent alone. They can bring it up; the others can only react.
  String knowledge;
  /// Answers for this agent. Null: the service's backend (the usual case: everyone shares one model).
  Chat_Backend? backend;
  /// How likely this agent is to be picked when several could speak next (1.0 = normal).
  double weight;

  /// The first word of [name] without "the" ("Ghost" for "the Ghost of Total Recall"), used to spot who is addressed.
  String get shortName {
    final List<String> words = name.split(RegExp(r'\s+')).where((w) => w.isNotEmpty && w.toLowerCase() != 'the').toList();
    return words.isEmpty ? name : words.first.replaceAll(RegExp(r'[^\w-]'), '');
  }

  @override
  String toString() => name;
}

/// One thing said in a banter.
class Banter_Line {
  const Banter_Line({ required this.agentId, required this.name, required this.text, required this.at, required this.turn });

  final String agentId;
  final String name;
  final String text;
  final DateTime at;
  /// 0 for the first line of the conversation.
  final int turn;

  Map<String, dynamic> toJson() => <String, dynamic>{ 'agentId': agentId, 'name': name, 'text': text, 'at': at.toUtc().toIso8601String(), 'turn': turn };

  @override
  String toString() => '$name: $text';
}

enum Banter_State {
  /// Not started yet, or [Banter_Service.stop]ped.
  idle,
  running,
  paused,
}

/// Two or more agents sharing one model talk to each other, turn after turn, until [pause] (or [stop]).
///
/// Every agent sees the conversation from its own side: its own lines as the assistant, everyone else's as
/// "Name: line" from the user, plus its persona, its private [Banter_Agent.knowledge] and the [topic].
/// Who speaks next: never the same agent twice in a row; someone addressed by name in the last line goes next;
/// otherwise whoever has been quiet longest (ties broken by [Banter_Agent.weight]).
///
/// Turns run one at a time (a single on-device model is never asked twice at once). Pausing during a turn
/// discards that turn's line when it arrives, so nothing shows up after [pause] returns.
///
/// ```dart
/// final banter = Banter_Service(dialogue_service!, agents: [ ghost, angel ], topic: 'what the user did today');
/// banter.lines.listen((line) => print(line));
/// banter.start();
/// // ...the user comes back:
/// banter.pause();
/// ```
class Banter_Service {
  Banter_Service(this.backend, {
    List<Banter_Agent>? agents,
    this.topic = '',
    this.opener,
    this.pauseBetween = const Duration(seconds: 4),
    this.pacing,
    this.maxWords = 30,
    this.maxTurns,
    this.contextLines = 12,
    this.timeout = const Duration(seconds: 60),
    String? rules,
    math.Random? random,
  }) : agents = agents ?? <Banter_Agent>[],
       rules = rules ?? defaultRules,
       _random = random ?? math.Random();

  /// The model every agent talks through unless it has its own [Banter_Agent.backend].
  Chat_Backend backend;
  /// Everyone taking part (at least two to [start]). Safe to edit between turns.
  final List<Banter_Agent> agents;
  /// What they talk about. Empty: whatever comes up.
  String topic;
  /// The id of the agent who speaks first (the first agent when null or unknown).
  String? opener;
  /// The wait after each line before the next turn (when [pacing] is null), so people can read along.
  Duration pauseBetween;
  /// The wait after a given line, e.g. its reading time. Overrides [pauseBetween].
  Duration Function(Banter_Line line)? pacing;
  /// Lines are cut to about this many words.
  int maxWords;
  /// After this many lines since [start] / [resume] the banter pauses by itself. Null: no limit.
  int? maxTurns;
  /// How many past lines each agent is shown.
  int contextLines;
  /// How long one turn may take.
  Duration timeout;
  /// Instructions given to every agent.
  String rules;

  static const String defaultRules =
      'Keep it playful and kind. React to what was just said instead of starting over, and don\'t repeat earlier lines. '
      'Now and then ask one of the others something by name. Only mention facts you were given; never invent '
      'things about real people.';

  // ------------ State ------------ //

  /// Everything said so far, oldest first.
  final List<Banter_Line> transcript = <Banter_Line>[];

  /// Each line as it's said.
  Stream<Banter_Line> get lines => _lines.stream;

  /// Changes of [state].
  Stream<Banter_State> get states => _states.stream;

  /// The agent waiting on the model right now (null between turns): show a thought bubble over them.
  Stream<Banter_Agent?> get thinking => _thinking.stream;

  Banter_State get state => _state;
  bool get isRunning => _state == Banter_State.running;
  bool get isPaused => _state == Banter_State.paused;

  /// Who is thinking of their line right now.
  Banter_Agent? get currentSpeaker => _speaker;

  // ------------ Control ------------ //

  /// Starts (or resumes) the conversation. [topic] and [opener] replace the current ones; [fresh] clears the
  /// transcript first. Returns false when there are fewer than two agents.
  bool start({ String? topic, String? opener, bool fresh = false }) {
    if (agents.length < 2) return false;
    if (topic != null) this.topic = topic;
    if (opener != null) this.opener = opener;
    if (fresh) transcript.clear();
    if (_state == Banter_State.running) return true;
    _turnsThisRun = 0;
    _failures = 0;
    _setState(Banter_State.running);
    final int epoch = ++_epoch;
    unawaited(_run(epoch));
    return true;
  }

  /// Carries on after [pause], from where the conversation was.
  bool resume() => start();

  /// Stops after the current turn; that turn's line is thrown away. [resume] picks the conversation back up.
  void pause() {
    if (_state != Banter_State.running) return;
    _epoch++;
    _setSpeaker(null);
    _setState(Banter_State.paused);
  }

  /// Ends the conversation (the transcript is kept until [start] with `fresh: true`, or [reset]).
  void stop() {
    _epoch++;
    _setSpeaker(null);
    _setState(Banter_State.idle);
  }

  /// Stops and forgets everything said.
  void reset() {
    stop();
    transcript.clear();
  }

  /// Runs a single turn now, whatever the state (for tests or a "say something" button). Null when the model
  /// gave nothing usable.
  Future<Banter_Line?> step() => _takeTurn(_epoch, force: true);

  // ------------ Turns ------------ //

  Future<void> _run(int epoch) async {
    while (_epoch == epoch && _state == Banter_State.running) {
      if (maxTurns != null && _turnsThisRun >= maxTurns!) {
        pause();
        return;
      }
      final Banter_Line? line = await _takeTurn(epoch);
      if (_epoch != epoch || _state != Banter_State.running) return;
      if (line == null) {
        _failures++;
        if (_failures >= 3) { // the model is unavailable: don't spin
          pause();
          return;
        }
        await Future<void>.delayed(pauseBetween);
        continue;
      }
      _failures = 0;
      _turnsThisRun++;
      await Future<void>.delayed(pacing?.call(line) ?? pauseBetween);
    }
  }

  Future<Banter_Line?> _takeTurn(int epoch, { bool force = false }) async {
    if (agents.length < 2) return null;
    final Banter_Agent speaker = nextSpeaker();
    _setSpeaker(speaker);
    String? raw;
    try {
      raw = await (speaker.backend ?? backend).reply(historyFor(speaker), system: systemFor(speaker)).timeout(timeout);
    } catch (e) {
      print('Banter_Service: ${speaker.name} could not answer: $e');
    }
    if (!force && _epoch != epoch) return null; // paused or stopped meanwhile
    _setSpeaker(null);
    final String text = cleanLine(raw ?? '', speaker: speaker, others: agents.where((a) => a != speaker).toList(), maxWords: maxWords);
    if (text.isEmpty) return null;
    final Banter_Line line = Banter_Line(agentId: speaker.id, name: speaker.name, text: text, at: DateTime.now(), turn: transcript.length);
    transcript.add(line);
    if (!_lines.isClosed) _lines.add(line);
    return line;
  }

  /// Who speaks next (see the class description).
  Banter_Agent nextSpeaker() {
    if (transcript.isEmpty) {
      return agents.firstWhere((a) => a.id == opener, orElse: () => agents.first);
    }
    final Banter_Line last = transcript.last;
    final List<Banter_Agent> candidates = agents.where((a) => a.id != last.agentId).toList();
    if (candidates.isEmpty) return agents.first;
    if (candidates.length == 1) return candidates.first;
    final String said = last.text.toLowerCase();
    final List<Banter_Agent> addressed = candidates.where((a) => RegExp('\\b${RegExp.escape(a.shortName.toLowerCase())}\\b').hasMatch(said)).toList();
    if (addressed.length == 1) return addressed.first;
    final List<Banter_Agent> pool = addressed.isNotEmpty ? addressed : candidates;
    int quietFor(Banter_Agent a) {
      for (int i = transcript.length - 1; i >= 0; i--) {
        if (transcript[i].agentId == a.id) return transcript.length - 1 - i;
      }
      return transcript.length + 1; // never spoke
    }
    final int longest = pool.map(quietFor).reduce(math.max);
    final List<Banter_Agent> quietest = pool.where((a) => quietFor(a) == longest).toList();
    if (quietest.length == 1) return quietest.first;
    final double total = quietest.fold<double>(0.0, (sum, a) => sum + math.max(0.01, a.weight));
    double pick = _random.nextDouble() * total;
    for (final Banter_Agent a in quietest) {
      pick -= math.max(0.01, a.weight);
      if (pick <= 0) return a;
    }
    return quietest.last;
  }

  /// The conversation as [agent] sees it: a scene-setting message, then the recent lines (theirs as the
  /// assistant, everyone else's as "Name: line"). Always starts and ends with a user message.
  List<Chat_Message> historyFor(Banter_Agent agent) {
    final List<Banter_Agent> others = agents.where((a) => a != agent).toList();
    final List<Banter_Line> recent = (transcript.length > contextLines) ? transcript.sublist(transcript.length - contextLines) : transcript;
    final String scene = <String>[
      'You are chatting with ${_list(others.map((a) => a.name).toList())}.',
      if (topic.trim().isNotEmpty) 'Topic: ${topic.trim()}',
      if (recent.isEmpty) 'You speak first: open the conversation.',
    ].join('\n');
    final List<Chat_Message> messages = <Chat_Message>[ Chat_Message.user(scene) ];
    for (final Banter_Line line in recent) {
      if (line.agentId == agent.id) {
        messages.add(Chat_Message.assistant(line.text));
      } else if (messages.last.role == Chat_Role.user) {
        messages[messages.length - 1] = Chat_Message.user('${messages.last.text}\n${line.name}: ${line.text}');
      } else {
        messages.add(Chat_Message.user('${line.name}: ${line.text}'));
      }
    }
    if (messages.last.role != Chat_Role.user) messages.add(const Chat_Message.user('(Your turn again: add something new.)'));
    return messages;
  }

  /// [agent]'s system prompt: persona, the rules, and what only they know.
  String systemFor(Banter_Agent agent) {
    final List<String> others = agents.where((a) => a != agent).map((a) => a.name).toList();
    return <String>[
      agent.persona.trim(),
      'You are ${agent.name}, in a casual back-and-forth with ${_list(others)}. $rules',
      if (agent.knowledge.trim().isNotEmpty) 'What only you know (the others don\'t, so you can bring it up):\n${agent.knowledge.trim()}',
      'Reply with only your own next line: no name in front, no stage directions, no lists, at most $maxWords words.',
    ].where((p) => p.isNotEmpty).join('\n\n');
  }

  // ------------ Cleaning ------------ //

  /// Tidies a model's line: no reasoning blocks, no "Name:" prefix, no lines written for the [others], no leading
  /// stage directions or wrapping quotes, one line, at most about [maxWords] words (cut at a sentence end when possible).
  static String cleanLine(String raw, { required Banter_Agent speaker, List<Banter_Agent> others = const <Banter_Agent>[], int maxWords = 30 }) {
    String text = Chat_Backend.stripThinking(raw).trim();
    if (text.isEmpty) return '';
    final List<String> names = <String>{ speaker.name, speaker.shortName, for (final Banter_Agent o in others) ...<String>[ o.name, o.shortName ] }
        .where((n) => n.isNotEmpty).toList()..sort((a, b) => b.length.compareTo(a.length));
    final String namePattern = names.map(RegExp.escape).join('|');
    final RegExp prefix = RegExp('^\\s*(?:\\*\\*)?(?:the\\s+)?(?:$namePattern)(?:\\*\\*)?\\s*[:\\-–—]\\s*', caseSensitive: false);
    text = text.replaceFirst(prefix, '');
    // the model sometimes writes the others' replies too: keep only this speaker's part
    final Match? someoneElse = RegExp('\\n\\s*(?:\\*\\*)?(?:the\\s+)?(?:$namePattern)(?:\\*\\*)?\\s*:', caseSensitive: false).firstMatch(text);
    if (someoneElse != null) text = text.substring(0, someoneElse.start);
    text = text.replaceFirst(RegExp(r'^\s*(?:\*[^*\n]{1,60}\*|\([^)\n]{1,60}\)|\[[^\]\n]{1,60}\])\s*'), ''); // *leans in* / (laughs)
    text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.length >= 2 && ((text.startsWith('"') && text.endsWith('"')) || (text.startsWith('“') && text.endsWith('”')))) {
      text = text.substring(1, text.length - 1).trim();
    }
    final List<String> words = text.split(' ');
    if (words.length <= maxWords) return text;
    final String cut = words.take(maxWords).join(' ');
    final int end = math.max(cut.lastIndexOf('. '), math.max(cut.lastIndexOf('! '), cut.lastIndexOf('? ')));
    if (end > cut.length ~/ 3) return cut.substring(0, end + 1);
    return '${cut.replaceFirst(RegExp(r'[\s,;:\-]+$'), '')}…';
  }

  static String _list(List<String> names) {
    if (names.isEmpty) return 'nobody';
    if (names.length == 1) return names.first;
    return '${names.sublist(0, names.length - 1).join(', ')} and ${names.last}';
  }

  void _setState(Banter_State state) {
    if (_state == state) return;
    _state = state;
    if (!_states.isClosed) _states.add(state);
  }

  void _setSpeaker(Banter_Agent? agent) {
    if (_speaker == agent) return;
    _speaker = agent;
    if (!_thinking.isClosed) _thinking.add(agent);
  }

  /// Stops and closes the streams.
  Future<void> dispose() async {
    stop();
    await _lines.close();
    await _states.close();
    await _thinking.close();
  }

  final math.Random _random;
  Banter_State _state = Banter_State.idle;
  Banter_Agent? _speaker;
  int _epoch = 0;
  int _turnsThisRun = 0;
  int _failures = 0;
  final StreamController<Banter_Line> _lines = StreamController<Banter_Line>.broadcast();
  final StreamController<Banter_State> _states = StreamController<Banter_State>.broadcast();
  final StreamController<Banter_Agent?> _thinking = StreamController<Banter_Agent?>.broadcast();
}
