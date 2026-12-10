import 'dart:convert';
import 'dart:math';

/// Port the session server listens on by default (WebSocket at `ws://<host>:8787/ws`).
const int multiplayerPort = 8787;

/// UDP port lobbies are announced on over the local network (see Lobby_Beacon).
const int lobbyBeaconPort = 8788;

/// Longest message either side will read, in characters.
const int maxMessageLength = 16 * 1024;

/// Longest chat line, in characters.
const int maxChatLength = 280;

/// Longest player name, in characters.
const int maxNameLength = 24;

/// Every message between Multiplayer_Client and Multiplayer_Server is a JSON object with a "type" (one of these).
abstract final class Message_Type {
  // ---------------- client -> server ----------------
  static const String create = "create";   // {player, maxPlayers?, meta?}: open a new session and join it as host
  static const String join = "join";       // {code, player}
  static const String leave = "leave";     // {}
  static const String profile = "profile"; // {player}: name, look or ready changed
  static const String state = "state";     // {state}: position, pose... relayed to everyone else in the session
  static const String chat = "chat";       // {text}
  static const String start = "start";     // {activity, options?}: host only
  static const String kick = "kick";       // {id}: host only
  static const String ping = "ping";       // {}

  // ---------------- server -> client ----------------
  static const String welcome = "welcome"; // {you, session}: you're in (after create or join)
  static const String joined = "joined";   // {player}: someone else came in
  static const String left = "left";       // {id, reason}: someone left ("left", "disconnected", "kicked")
  static const String player = "player";   // {player}: someone's name, look or ready changed
  static const String host = "host";       // {id}: the host left and [id] took over
  static const String started = "started"; // {activity, options}: the host started something
  static const String pong = "pong";       // {}
  static const String error = "error";     // {code, message}: see Multiplayer_Error
}

/// The "code" of an error message.
abstract final class Multiplayer_Error {
  static const String badRequest = "bad_request";
  static const String noSession = "no_session";   // no session with that code
  static const String full = "full";              // the session has its maximum number of players
  static const String busy = "busy";              // the server has its maximum number of sessions
  static const String notHost = "not_host";       // only the host can do that
  static const String notInSession = "not_in_session";
  static const String kicked = "kicked";          // the host removed you
  static const String serverClosed = "server_closed";
  // client-side only
  static const String badCode = "bad_code";
  static const String badAddress = "bad_address";
  static const String unreachable = "unreachable";
  static const String timeout = "timeout";
}

/// One player in a session: who they are ([name]), how the app should draw them ([look], app-defined),
/// whether they're [isReady], and the latest [state] they sent (position, pose... also app-defined).
class Player_Info {
  Player_Info({ this.id = "", required String name, Map<String, dynamic>? look, this.isReady = false, Map<String, dynamic>? state })
    : name = cleanPlayerName(name),
      look = look ?? <String, dynamic>{},
      state = state ?? <String, dynamic>{};

  /// Given by the server when the player joins.
  final String id;
  String name;
  Map<String, dynamic> look;
  bool isReady;
  Map<String, dynamic> state;

  /// The same player with a different [id] (the server assigns ids).
  Player_Info withId(String id) => Player_Info(id: id, name: name, look: look, isReady: isReady, state: state);

  Map<String, dynamic> toJson() => <String, dynamic>{ "id": id, "name": name, "look": look, "ready": isReady, "state": state };

  static Player_Info fromJson(Map<dynamic, dynamic> json) => Player_Info(
    id: json["id"]?.toString() ?? "",
    name: json["name"]?.toString() ?? "",
    look: jsonMap(json["look"]),
    isReady: json["ready"] == true,
    state: jsonMap(json["state"]),
  );

  @override
  String toString() => "Player_Info($id, $name)";
}

/// A session (lobby) on the server: its [code], who's in it (in the order they joined) and who's hosting.
class Session_Info {
  Session_Info({ required this.code, required this.hostId, this.maxPlayers = 8, Map<String, Player_Info>? players, this.activity, Map<String, dynamic>? meta })
    : players = players ?? <String, Player_Info>{},
      meta = meta ?? <String, dynamic>{};

  final String code;
  String hostId;
  final int maxPlayers;
  /// Player id -> player, oldest first.
  final Map<String, Player_Info> players;
  /// What the host last started (see Multiplayer_Client.start), if anything.
  String? activity;
  /// Anything the host attached when creating it (app-defined, e.g. the lobby's name).
  final Map<String, dynamic> meta;

  bool get isFull => players.length >= maxPlayers;
  Player_Info? get host => players[hostId];

  Map<String, dynamic> toJson() => <String, dynamic>{
    "code": code,
    "host": hostId,
    "maxPlayers": maxPlayers,
    "players": <Map<String, dynamic>>[ for (final player in players.values) player.toJson() ],
    if (activity != null) "activity": activity,
    "meta": meta,
  };

  static Session_Info fromJson(Map<dynamic, dynamic> json) {
    final Map<String, Player_Info> players = <String, Player_Info>{};
    for (final entry in (json["players"] as List? ?? const <Object?>[]).whereType<Map>()) {
      final Player_Info player = Player_Info.fromJson(entry);
      if (player.id.isNotEmpty) players[player.id] = player;
    }
    return Session_Info(
      code: json["code"]?.toString() ?? "",
      hostId: json["host"]?.toString() ?? "",
      maxPlayers: (json["maxPlayers"] as num?)?.toInt() ?? 8,
      players: players,
      activity: json["activity"]?.toString(),
      meta: jsonMap(json["meta"]),
    );
  }
}

/// A chat line as everyone in the session receives it.
class Chat_Line {
  const Chat_Line({ required this.playerId, required this.name, required this.text, required this.at });

  final String playerId;
  final String name;
  final String text;
  final DateTime at;

  Map<String, dynamic> toJson() => <String, dynamic>{ "id": playerId, "name": name, "text": text, "at": at.toUtc().toIso8601String() };

  static Chat_Line fromJson(Map<dynamic, dynamic> json) => Chat_Line(
    playerId: json["id"]?.toString() ?? "",
    name: json["name"]?.toString() ?? "",
    text: json["text"]?.toString() ?? "",
    at: DateTime.tryParse(json["at"]?.toString() ?? "")?.toLocal() ?? DateTime.now(),
  );
}

// ---------------- Session codes ----------------

/// Session codes skip look-alike characters (no I, O, 0 or 1), so they're easy to read out to a friend.
const String sessionCodeAlphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
const int sessionCodeLength = 6;

String newSessionCode(Random random) => String.fromCharCodes(<int>[
  for (int i = 0; i < sessionCodeLength; i++) sessionCodeAlphabet.codeUnitAt(random.nextInt(sessionCodeAlphabet.length)),
]);

/// " k7m-2qx " -> "K7M2QX".
String normalizeSessionCode(String code) => code.toUpperCase().replaceAll(RegExp(r"[^A-Z0-9]"), "");

bool isValidSessionCode(String code) =>
  code.length == sessionCodeLength && code.split("").every((char) => sessionCodeAlphabet.contains(char));

// ---------------- Addresses ----------------

/// The WebSocket address of a session server from what a person might type:
/// "10.0.0.92", "10.0.0.92:8787", "http://host:8787", "ws://host:8787/ws" or "wss://lobby.example.com".
/// Null when there's no host in it.
Uri? multiplayerUri(String address, { int port = multiplayerPort }) {
  String text = address.trim();
  if (text.isEmpty) return null;
  if (!text.contains("://")) text = "ws://$text";
  final Uri? parsed = Uri.tryParse(text);
  if (parsed == null || parsed.host.isEmpty) return null;
  final bool isSecure = parsed.scheme == "https" || parsed.scheme == "wss";
  return Uri(
    scheme: (isSecure) ? "wss" : "ws",
    host: parsed.host,
    port: (parsed.hasPort) ? parsed.port : (isSecure) ? 443 : port,
    path: (parsed.path.isEmpty || parsed.path == "/") ? "/ws" : parsed.path,
  );
}

/// "10.0.0.92:8787" for showing (and typing back in).
String describeServer(Uri uri) => (uri.scheme == "wss") ? "wss://${uri.host}${(uri.port == 443) ? "" : ":${uri.port}"}" : "${uri.host}:${uri.port}";

// ---------------- Messages ----------------

String encodeMessage(String type, [ Map<String, dynamic> body = const <String, dynamic>{} ]) =>
  jsonEncode(<String, dynamic>{ ...body, "type": type });

/// The message in [data], or null if it isn't a JSON object with a "type" (or is too long).
Map<String, dynamic>? decodeMessage(Object? data) {
  if (data is! String || data.length > maxMessageLength) return null;
  try {
    final Object? json = jsonDecode(data);
    if (json is Map<String, dynamic> && json["type"] is String) return json;
  } catch (_) { }
  return null;
}

/// [value] as a JSON object (empty if it isn't one).
Map<String, dynamic> jsonMap(Object? value) {
  if (value is! Map) return <String, dynamic>{};
  return <String, dynamic>{ for (final entry in value.entries) entry.key.toString(): entry.value };
}

/// Trimmed, single-spaced, at most [maxNameLength] characters; "Player" when empty.
String cleanPlayerName(String name) {
  final String text = name.trim().replaceAll(RegExp(r"\s+"), " ");
  if (text.isEmpty) return "Player";
  return (text.length > maxNameLength) ? text.substring(0, maxNameLength).trimRight() : text;
}

/// Trimmed, single-spaced, at most [maxChatLength] characters (may be empty).
String cleanChatText(String text) {
  final String clean = text.trim().replaceAll(RegExp(r"\s+"), " ");
  return (clean.length > maxChatLength) ? clean.substring(0, maxChatLength).trimRight() : clean;
}
