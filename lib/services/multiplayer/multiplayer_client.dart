import 'dart:async';
import 'dart:io';

import 'package:communist_plant/services/multiplayer/multiplayer_protocol.dart';

enum Multiplayer_Status { offline, connecting, connected }

enum Multiplayer_Event_Kind {
  welcome,      // you're in: [Multiplayer_Client.session] is set
  joined,       // [player] came in
  left,         // [player] left ([message] is why: "left", "disconnected" or "kicked")
  updated,      // [player] changed their name, look or ready
  state,        // [playerId] sent a new [state]
  chat,         // [chat]
  started,      // the host started [activity] with [options]
  hostChanged,  // [playerId] is the new host
  error,        // the server refused something ([code], [message])
  disconnected, // you're out: lost connection, kicked, or the lobby closed ([code], [message])
}

/// Something that happened in the session.
class Multiplayer_Event {
  const Multiplayer_Event(this.kind, { this.playerId, this.player, this.state, this.chat, this.activity, this.options, this.code, this.message });

  final Multiplayer_Event_Kind kind;
  final String? playerId;
  final Player_Info? player;
  final Map<String, dynamic>? state;
  final Chat_Line? chat;
  final String? activity;
  final Map<String, dynamic>? options;
  final String? code;
  final String? message;

  @override
  String toString() => "Multiplayer_Event(${kind.name}${(playerId != null) ? ", $playerId" : ""}${(message != null) ? ", $message" : ""})";
}

/// Why creating or joining a session didn't work. [message] is written to be shown to the player.
class Multiplayer_Exception implements Exception {
  const Multiplayer_Exception(this.code, this.message);

  final String code; // see Multiplayer_Error
  final String message;

  @override
  String toString() => message;
}

/// Joins multiplayer sessions on a Multiplayer_Server (pure Dart, dart:io WebSockets).
///
/// ```dart
/// final client = Multiplayer_Client();
/// client.events.listen((event) => print(event)); // joined, left, state, chat...
/// final Session_Info lobby = await client.create('10.0.0.92:8787', Player_Info(name: 'Sam', look: {'avatar': 'Boy'}));
/// print('Tell your friends: ${lobby.code}');
/// // a friend: await client.join('10.0.0.92:8787', 'K7M2QX', Player_Info(name: 'Alex'));
/// client.sendState({'x': 4.5, 'y': 7.2, 'pose': 'RWalk'});
/// client.chat('hi!');
/// await client.leave();
/// ```
///
/// [session] always reflects the latest known state (players, host, their last state), so a UI can redraw
/// from it on every event. Nothing here throws except [create] and [join] (Multiplayer_Exception).
class Multiplayer_Client {
  Multiplayer_Client({ this.timeout = const Duration(seconds: 6) });

  /// How long to wait for the server to accept a connection or answer create / join.
  final Duration timeout;

  final StreamController<Multiplayer_Event> _events = StreamController<Multiplayer_Event>.broadcast();
  Stream<Multiplayer_Event> get events => _events.stream;

  Multiplayer_Status get status => _status;
  Multiplayer_Status _status = Multiplayer_Status.offline;

  /// The server currently connected to (ws://host:port/ws).
  Uri? get server => _server;
  Uri? _server;

  /// The session you're in, or null.
  Session_Info? get session => _session;
  Session_Info? _session;

  /// Your player id in [session] (given by the server).
  String? get myId => _myId;
  String? _myId;

  bool get isInSession => _session != null && _socket != null;
  bool get isHost => _session != null && _session!.hostId == _myId;
  Player_Info? get me => (_myId == null) ? null : _session?.players[_myId];
  /// Everyone else in the session, oldest first.
  List<Player_Info> get others => <Player_Info>[ for (final player in _session?.players.values ?? const <Player_Info>[]) if (player.id != _myId) player ];

  WebSocket? _socket;
  StreamSubscription<dynamic>? _subscription;
  Completer<Session_Info>? _pending; // create / join waiting for "welcome" (or an error)
  bool _isClosing = false;

  // ---------------- Sessions ----------------

  /// Opens a new session on the server at [serverAddress] ("10.0.0.92:8787", "ws://...") and joins it as host.
  /// [meta] is shared with everyone who joins (e.g. the lobby's name).
  Future<Session_Info> create(String serverAddress, Player_Info me, { int maxPlayers = 8, Map<String, dynamic> meta = const <String, dynamic>{} }) async {
    await _connect(serverAddress);
    return _request(Message_Type.create, <String, dynamic>{ "player": me.toJson(), "maxPlayers": maxPlayers, "meta": meta });
  }

  /// Joins the session with [code] on the server at [serverAddress].
  Future<Session_Info> join(String serverAddress, String code, Player_Info me) async {
    final String normalized = normalizeSessionCode(code);
    if (!isValidSessionCode(normalized)) throw const Multiplayer_Exception(Multiplayer_Error.badCode, "Lobby codes are 6 letters and numbers.");
    await _connect(serverAddress);
    return _request(Message_Type.join, <String, dynamic>{ "code": normalized, "player": me.toJson() });
  }

  /// Leaves the session and disconnects.
  Future<void> leave() async {
    if (_session != null) _send(Message_Type.leave);
    await disconnect();
  }

  /// Closes the connection without telling anyone first (the server notices and tells the others).
  Future<void> disconnect() async {
    final WebSocket? socket = _socket;
    _isClosing = true;
    _failPending(const Multiplayer_Exception(Multiplayer_Error.unreachable, "Disconnected."));
    await _subscription?.cancel();
    _subscription = null;
    _socket = null;
    _session = null;
    _myId = null;
    _server = null;
    _status = Multiplayer_Status.offline;
    if (socket != null) await socket.close(WebSocketStatus.normalClosure).timeout(const Duration(seconds: 2), onTimeout: () => null);
    _isClosing = false;
  }

  Future<void> dispose() async {
    await leave();
    await _events.close();
  }

  // ---------------- In a session ----------------

  /// Sends your latest state (position, pose...) to everyone else. Keep it small and at most ~15 a second.
  bool sendState(Map<String, dynamic> state) {
    if (_session == null) return false;
    me?.state = state;
    return _send(Message_Type.state, <String, dynamic>{ "state": state });
  }

  /// Changes how you appear to everyone ([name], [look]) and whether you're [ready].
  bool updateProfile({ String? name, Map<String, dynamic>? look, bool? ready }) {
    final Player_Info? current = me;
    if (current == null) return false;
    final Player_Info update = Player_Info(name: name ?? current.name, look: look ?? current.look, isReady: ready ?? current.isReady);
    return _send(Message_Type.profile, <String, dynamic>{ "player": update.toJson() });
  }

  bool setReady(bool ready) => updateProfile(ready: ready);

  /// Says [text] to everyone in the session (you get it back as a chat event too).
  bool chat(String text) {
    final String clean = cleanChatText(text);
    if (clean.isEmpty || _session == null) return false;
    return _send(Message_Type.chat, <String, dynamic>{ "text": clean });
  }

  /// Host only: starts [activity] for everyone (each player gets a "started" event).
  bool start(String activity, { Map<String, dynamic> options = const <String, dynamic>{} }) {
    if (!isHost) return false;
    return _send(Message_Type.start, <String, dynamic>{ "activity": activity, "options": options });
  }

  /// Host only: removes [playerId] from the session.
  bool kick(String playerId) {
    if (!isHost || playerId == _myId) return false;
    return _send(Message_Type.kick, <String, dynamic>{ "id": playerId });
  }

  // ---------------- Connection ----------------

  Future<void> _connect(String address) async {
    final Uri? uri = multiplayerUri(address);
    if (uri == null) throw Multiplayer_Exception(Multiplayer_Error.badAddress, "\"$address\" isn't a server address.");
    if (_socket != null && _server == uri) return; // already connected there (e.g. hosting, then a new lobby)
    await disconnect();
    _status = Multiplayer_Status.connecting;
    final Future<WebSocket> connecting = WebSocket.connect(uri.toString());
    try {
      final WebSocket socket = await connecting.timeout(timeout);
      socket.pingInterval = const Duration(seconds: 15);
      _socket = socket;
      _server = uri;
      _subscription = socket.listen(_onData, onDone: () => _onClosed(socket), onError: (Object error) => _onClosed(socket), cancelOnError: true);
    } catch (error) {
      if (error is TimeoutException) unawaited(connecting.then<void>((WebSocket orphan) { orphan.close(); }, onError: (Object _) { })); // connected too late: hang up
      _status = Multiplayer_Status.offline;
      throw Multiplayer_Exception(Multiplayer_Error.unreachable, "Couldn't reach a lobby server at ${describeServer(uri)}.");
    }
  }

  Future<Session_Info> _request(String type, Map<String, dynamic> body) {
    _failPending(const Multiplayer_Exception(Multiplayer_Error.badRequest, "Replaced by a newer request."));
    final Completer<Session_Info> completer = Completer<Session_Info>();
    _pending = completer;
    if (!_send(type, body)) {
      _pending = null;
      return Future<Session_Info>.error(const Multiplayer_Exception(Multiplayer_Error.unreachable, "Not connected to the server."));
    }
    return completer.future.timeout(timeout, onTimeout: () {
      if (identical(_pending, completer)) _pending = null;
      throw const Multiplayer_Exception(Multiplayer_Error.timeout, "The server didn't answer.");
    });
  }

  void _failPending(Multiplayer_Exception error) {
    final Completer<Session_Info>? pending = _pending;
    _pending = null;
    if (pending != null && !pending.isCompleted) pending.completeError(error);
  }

  bool _send(String type, [ Map<String, dynamic> body = const <String, dynamic>{} ]) {
    final WebSocket? socket = _socket;
    if (socket == null || socket.readyState != WebSocket.open) return false;
    socket.add(encodeMessage(type, body));
    return true;
  }

  void _onClosed(WebSocket socket) {
    if (!identical(socket, _socket) || _isClosing) return;
    final bool wasInSession = _session != null;
    _socket = null;
    _subscription = null;
    _session = null;
    _myId = null;
    _server = null;
    _status = Multiplayer_Status.offline;
    _failPending(const Multiplayer_Exception(Multiplayer_Error.unreachable, "Lost the connection to the server."));
    if (wasInSession) _emit(const Multiplayer_Event(Multiplayer_Event_Kind.disconnected, code: Multiplayer_Error.unreachable, message: "Lost the connection to the lobby."));
  }

  void _onData(Object? data) {
    final Map<String, dynamic>? message = decodeMessage(data);
    if (message == null) return;
    final Session_Info? session = _session;
    switch (message["type"]) {
      case Message_Type.welcome: {
        _myId = message["you"]?.toString();
        final Session_Info joined = Session_Info.fromJson(jsonMap(message["session"]));
        _session = joined;
        _status = Multiplayer_Status.connected;
        final Completer<Session_Info>? pending = _pending;
        _pending = null;
        if (pending != null && !pending.isCompleted) pending.complete(joined);
        _emit(const Multiplayer_Event(Multiplayer_Event_Kind.welcome));
      }
      case Message_Type.joined: {
        final Player_Info player = Player_Info.fromJson(jsonMap(message["player"]));
        session?.players[player.id] = player;
        _emit(Multiplayer_Event(Multiplayer_Event_Kind.joined, playerId: player.id, player: player));
      }
      case Message_Type.left: {
        final String id = message["id"]?.toString() ?? "";
        final Player_Info? player = session?.players.remove(id);
        _emit(Multiplayer_Event(Multiplayer_Event_Kind.left, playerId: id, player: player, message: message["reason"]?.toString()));
      }
      case Message_Type.player: {
        final Player_Info player = Player_Info.fromJson(jsonMap(message["player"]));
        session?.players[player.id] = player;
        _emit(Multiplayer_Event(Multiplayer_Event_Kind.updated, playerId: player.id, player: player));
      }
      case Message_Type.state: {
        final String id = message["id"]?.toString() ?? "";
        final Map<String, dynamic> state = jsonMap(message["state"]);
        session?.players[id]?.state = state;
        _emit(Multiplayer_Event(Multiplayer_Event_Kind.state, playerId: id, state: state));
      }
      case Message_Type.chat: {
        final Chat_Line line = Chat_Line.fromJson(message);
        _emit(Multiplayer_Event(Multiplayer_Event_Kind.chat, playerId: line.playerId, chat: line));
      }
      case Message_Type.host: {
        final String id = message["id"]?.toString() ?? "";
        session?.hostId = id;
        _emit(Multiplayer_Event(Multiplayer_Event_Kind.hostChanged, playerId: id));
      }
      case Message_Type.started: {
        final String activity = message["activity"]?.toString() ?? "";
        session?.activity = activity;
        _emit(Multiplayer_Event(Multiplayer_Event_Kind.started, activity: activity, options: jsonMap(message["options"])));
      }
      case Message_Type.error: {
        _onError(message["code"]?.toString() ?? Multiplayer_Error.badRequest, message["message"]?.toString() ?? "Something went wrong.");
      }
      default:
        break; // pong, or something newer than this client
    }
  }

  void _onError(String code, String message) {
    if (code == Multiplayer_Error.kicked || code == Multiplayer_Error.serverClosed) { // out of the session
      _session = null;
      _myId = null;
      _emit(Multiplayer_Event(Multiplayer_Event_Kind.disconnected, code: code, message: message));
      unawaited(disconnect());
      return;
    }
    final Completer<Session_Info>? pending = _pending;
    if (pending != null && !pending.isCompleted) {
      _pending = null;
      pending.completeError(Multiplayer_Exception(code, message));
      return;
    }
    _emit(Multiplayer_Event(Multiplayer_Event_Kind.error, code: code, message: message));
  }

  void _emit(Multiplayer_Event event) {
    if (!_events.isClosed) _events.add(event);
  }
}
