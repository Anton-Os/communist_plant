import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:communist_plant/services/multiplayer/multiplayer_protocol.dart';

/// One WebSocket connected to the server.
class _Connection {
  _Connection(this.socket, this.id);

  final WebSocket socket;
  final String id;
  _Session? session;
  Player_Info? player;

  // flood control
  int stateSecond = 0;
  int statesThisSecond = 0;
  DateTime lastChat = DateTime(0);

  void send(String text) {
    if (socket.readyState == WebSocket.open) socket.add(text);
  }
}

class _Session {
  _Session(this.info);

  final Session_Info info;
  final Map<String, _Connection> members = <String, _Connection>{}; // oldest first
}

/// Hosts multiplayer sessions ("lobbies") over WebSockets. Pure Dart (dart:io), so it runs:
///  * inside the app, to host a lobby on the phone for friends on the same Wi-Fi,
///  * on a home server or PC: `dart run communist_plant:multiplayer_server --port 8787`.
///
/// A player opens a session with a 6-character code and friends join with that code. Everyone in a
/// session sees who's there (Player_Info), state updates (positions, poses...) are relayed to the others,
/// chat goes to everyone, and when the host leaves, the player who's been there longest takes over.
/// The server keeps nothing on disk: an empty session is gone.
///
/// Endpoints: `GET /health` (JSON counts) and the WebSocket at `/ws` (see Message_Type for the messages).
class Multiplayer_Server {
  Multiplayer_Server({ int maxPlayers = 8, this.maxSessions = 200, this.maxStatesPerSecond = 30, this.log, Random? random })
    : maxPlayers = max(2, maxPlayers),
      _random = random ?? Random.secure();

  /// Most players in one session (a host can ask for fewer).
  final int maxPlayers;
  final int maxSessions;
  /// State updates beyond this, per player per second, are dropped.
  final int maxStatesPerSecond;
  /// Where connection and session events are reported (e.g. print). Null: quiet.
  final void Function(String message)? log;

  final Random _random;
  HttpServer? _http;
  final Map<String, _Session> _sessions = <String, _Session>{};
  final Set<_Connection> _connections = <_Connection>{};
  int _nextId = 0;

  bool get isRunning => _http != null;
  /// The port it's listening on (useful after starting on port 0), or 0 when stopped.
  int get port => _http?.port ?? 0;
  int get sessionCount => _sessions.length;
  int get playerCount => _connections.where((connection) => connection.session != null).length;
  Iterable<Session_Info> get sessions => _sessions.values.map((session) => session.info);

  /// Starts listening on [address] (default: every IPv4 interface) and [port] (0 picks a free one).
  /// Returns the port. Throws a SocketException if the port is taken.
  Future<int> start({ Object? address, int port = multiplayerPort }) async {
    final HttpServer? running = _http;
    if (running != null) return running.port;
    final HttpServer http = await HttpServer.bind(address ?? InternetAddress.anyIPv4, port);
    _http = http;
    http.listen(_handleRequest, onError: (Object error) => _log("server error: $error"));
    _log("listening on ${http.address.address}:${http.port}");
    return http.port;
  }

  /// Tells everyone the lobby closed, disconnects them and stops listening.
  Future<void> stop() async {
    final HttpServer? http = _http;
    if (http == null) return;
    _http = null;
    final List<_Connection> connections = _connections.toList();
    _connections.clear();
    _sessions.clear();
    for (final connection in connections) {
      connection.session = null;
      _error(connection, Multiplayer_Error.serverClosed, "The lobby closed.");
    }
    await Future.wait(<Future<dynamic>>[
      for (final connection in connections) connection.socket.close(WebSocketStatus.goingAway, "server closed"),
    ]).timeout(const Duration(seconds: 2), onTimeout: () => <dynamic>[]);
    await http.close(force: true);
    _log("stopped");
  }

  // ---------------- Connections ----------------

  Future<void> _handleRequest(HttpRequest request) async {
    final String path = request.uri.path;
    if (path == "/ws" && WebSocketTransformer.isUpgradeRequest(request)) {
      try {
        final WebSocket socket = await WebSocketTransformer.upgrade(request);
        socket.pingInterval = const Duration(seconds: 15); // notices phones that vanished without closing
        _accept(socket);
      } catch (error) {
        _log("websocket upgrade failed: $error");
      }
      return;
    }
    final HttpResponse response = request.response;
    if (path == "/" || path == "/health") {
      response.headers.contentType = ContentType.json;
      response.write(jsonEncode(<String, dynamic>{ "ok": true, "sessions": sessionCount, "players": playerCount }));
    } else {
      response.statusCode = HttpStatus.notFound;
    }
    await response.close();
  }

  void _accept(WebSocket socket) {
    if (_http == null) {
      socket.close(WebSocketStatus.goingAway, "server closed");
      return;
    }
    final _Connection connection = _Connection(socket, "p${_nextId++}${_random.nextInt(0xFFFFFF).toRadixString(36)}");
    _connections.add(connection);
    socket.listen(
      (Object? data) => _handle(connection, data),
      onDone: () => _drop(connection),
      onError: (Object error) => _drop(connection),
      cancelOnError: true,
    );
  }

  void _drop(_Connection connection) {
    if (!_connections.remove(connection)) return;
    _leave(connection, "disconnected");
  }

  void _handle(_Connection connection, Object? data) {
    final Map<String, dynamic>? message = decodeMessage(data);
    if (message == null) {
      _error(connection, Multiplayer_Error.badRequest, "That message couldn't be read.");
      return;
    }
    switch (message["type"]) {
      case Message_Type.ping: connection.send(encodeMessage(Message_Type.pong));
      case Message_Type.create: _create(connection, message);
      case Message_Type.join: _join(connection, message);
      case Message_Type.leave: _leave(connection, "left");
      case Message_Type.profile: _profile(connection, message);
      case Message_Type.state: _state(connection, message);
      case Message_Type.chat: _chat(connection, message);
      case Message_Type.start: _start(connection, message);
      case Message_Type.kick: _kick(connection, message);
      default: _error(connection, Multiplayer_Error.badRequest, "Unknown message type '${message["type"]}'.");
    }
  }

  // ---------------- Sessions ----------------

  void _create(_Connection connection, Map<String, dynamic> message) {
    if (connection.session != null) _leave(connection, "left"); // one session at a time
    if (_sessions.length >= maxSessions) {
      _error(connection, Multiplayer_Error.busy, "The server is full right now. Try again in a bit.");
      return;
    }
    final int limit = ((message["maxPlayers"] as num?)?.toInt() ?? maxPlayers).clamp(2, maxPlayers).toInt();
    String code = newSessionCode(_random);
    while (_sessions.containsKey(code)) code = newSessionCode(_random);
    final _Session session = _Session(Session_Info(code: code, hostId: connection.id, maxPlayers: limit, meta: jsonMap(message["meta"])));
    _sessions[code] = session;
    _log("session $code opened");
    _add(connection, session, _playerFrom(connection, message["player"]));
  }

  void _join(_Connection connection, Map<String, dynamic> message) {
    final String code = normalizeSessionCode(message["code"]?.toString() ?? "");
    final _Session? session = _sessions[code];
    if (session == null) {
      _error(connection, Multiplayer_Error.noSession, "There's no lobby with the code $code here.");
      return;
    }
    if (identical(connection.session, session)) { // already in: just resend the session
      _welcome(connection);
      return;
    }
    if (session.members.length >= session.info.maxPlayers) {
      _error(connection, Multiplayer_Error.full, "That lobby is full (${session.info.maxPlayers} players).");
      return;
    }
    if (connection.session != null) _leave(connection, "left");
    _add(connection, session, _playerFrom(connection, message["player"]));
  }

  void _add(_Connection connection, _Session session, Player_Info player) {
    connection.session = session;
    connection.player = player;
    session.members[connection.id] = connection;
    session.info.players[connection.id] = player;
    _welcome(connection);
    _broadcast(session, encodeMessage(Message_Type.joined, <String, dynamic>{ "player": player.toJson() }), except: connection);
    _log("${player.name} joined ${session.info.code} (${session.members.length}/${session.info.maxPlayers})");
  }

  void _welcome(_Connection connection) {
    final _Session? session = connection.session;
    if (session == null) return;
    connection.send(encodeMessage(Message_Type.welcome, <String, dynamic>{ "you": connection.id, "session": session.info.toJson() }));
  }

  void _leave(_Connection connection, String reason) {
    final _Session? session = connection.session;
    if (session == null) return;
    connection.session = null;
    session.members.remove(connection.id);
    session.info.players.remove(connection.id);
    _log("${connection.player?.name ?? connection.id} left ${session.info.code} ($reason)");
    if (session.members.isEmpty) {
      _sessions.remove(session.info.code);
      _log("session ${session.info.code} closed");
      return;
    }
    _broadcast(session, encodeMessage(Message_Type.left, <String, dynamic>{ "id": connection.id, "reason": reason }));
    if (session.info.hostId == connection.id) {
      session.info.hostId = session.members.keys.first; // whoever has been here longest
      _broadcast(session, encodeMessage(Message_Type.host, <String, dynamic>{ "id": session.info.hostId }));
    }
  }

  void _profile(_Connection connection, Map<String, dynamic> message) {
    final _Session? session = connection.session;
    final Player_Info? current = connection.player;
    if (session == null || current == null) {
      _error(connection, Multiplayer_Error.notInSession, "Join a lobby first.");
      return;
    }
    final Player_Info update = _playerFrom(connection, message["player"]);
    current
      ..name = update.name
      ..look = update.look
      ..isReady = update.isReady;
    _broadcast(session, encodeMessage(Message_Type.player, <String, dynamic>{ "player": current.toJson() }));
  }

  void _state(_Connection connection, Map<String, dynamic> message) {
    final _Session? session = connection.session;
    final Player_Info? player = connection.player;
    if (session == null || player == null) return; // late updates after leaving: ignore quietly
    final int second = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (second != connection.stateSecond) {
      connection.stateSecond = second;
      connection.statesThisSecond = 0;
    }
    if (++connection.statesThisSecond > maxStatesPerSecond) return;
    final Map<String, dynamic> state = jsonMap(message["state"]);
    player.state = state; // newcomers see where everyone already is
    _broadcast(session, encodeMessage(Message_Type.state, <String, dynamic>{ "id": connection.id, "state": state }), except: connection);
  }

  void _chat(_Connection connection, Map<String, dynamic> message) {
    final _Session? session = connection.session;
    final Player_Info? player = connection.player;
    if (session == null || player == null) {
      _error(connection, Multiplayer_Error.notInSession, "Join a lobby first.");
      return;
    }
    final String text = cleanChatText(message["text"]?.toString() ?? "");
    final DateTime now = DateTime.now();
    if (text.isEmpty || now.difference(connection.lastChat) < const Duration(milliseconds: 400)) return;
    connection.lastChat = now;
    final Chat_Line line = Chat_Line(playerId: connection.id, name: player.name, text: text, at: now);
    _broadcast(session, encodeMessage(Message_Type.chat, line.toJson()));
  }

  void _start(_Connection connection, Map<String, dynamic> message) {
    final _Session? session = _hostSession(connection);
    if (session == null) return;
    final String activity = message["activity"]?.toString() ?? "";
    session.info.activity = activity;
    _broadcast(session, encodeMessage(Message_Type.started, <String, dynamic>{ "activity": activity, "options": jsonMap(message["options"]) }));
  }

  void _kick(_Connection connection, Map<String, dynamic> message) {
    final _Session? session = _hostSession(connection);
    if (session == null) return;
    final _Connection? target = session.members[message["id"]?.toString() ?? ""];
    if (target == null || identical(target, connection)) return;
    _error(target, Multiplayer_Error.kicked, "The host removed you from the lobby.");
    _leave(target, "kicked");
  }

  /// The session [connection] hosts, or null (and an error sent) if it doesn't host one.
  _Session? _hostSession(_Connection connection) {
    final _Session? session = connection.session;
    if (session == null) {
      _error(connection, Multiplayer_Error.notInSession, "Join a lobby first.");
      return null;
    }
    if (session.info.hostId != connection.id) {
      _error(connection, Multiplayer_Error.notHost, "Only the host can do that.");
      return null;
    }
    return session;
  }

  /// The player described in a message, with the connection's id (clients can't pick their own).
  Player_Info _playerFrom(_Connection connection, Object? json) {
    final Player_Info sent = (json is Map) ? Player_Info.fromJson(json) : Player_Info(name: "");
    return sent.withId(connection.id);
  }

  void _broadcast(_Session session, String text, { _Connection? except }) {
    for (final member in session.members.values) {
      if (!identical(member, except)) member.send(text);
    }
  }

  void _error(_Connection connection, String code, String message) =>
    connection.send(encodeMessage(Message_Type.error, <String, dynamic>{ "code": code, "message": message }));

  void _log(String message) => log?.call("Multiplayer_Server: $message");
}
