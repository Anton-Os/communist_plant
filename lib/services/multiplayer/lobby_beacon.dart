import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:communist_plant/services/multiplayer/multiplayer_protocol.dart';

/// A lobby announced on the local network.
class Lobby_Advert {
  const Lobby_Advert({
    required this.code,
    required this.hostName,
    this.address = "",
    this.port = multiplayerPort,
    this.players = 1,
    this.maxPlayers = 8,
    this.title = "",
  });

  final String code;
  final String hostName;
  /// Where the session server is: filled in from where the announcement came from.
  final String address;
  final int port;
  final int players;
  final int maxPlayers;
  /// App-defined name for the lobby ("Sam's apartment").
  final String title;

  /// What to give Multiplayer_Client.join: "192.168.1.23:8787".
  String get serverAddress => "$address:$port";
  bool get isFull => players >= maxPlayers;

  Map<String, dynamic> toJson() => <String, dynamic>{
    "code": code, "host": hostName, "port": port, "players": players, "maxPlayers": maxPlayers, "title": title,
  };

  /// Reads an announcement sent from [address] by an app called [app]; null if it's anything else.
  static Lobby_Advert? tryParse(List<int> bytes, String address, String app) {
    try {
      final Object? json = jsonDecode(utf8.decode(bytes));
      if (json is! Map || json["app"] != app) return null;
      final String code = normalizeSessionCode(json["code"]?.toString() ?? "");
      if (!isValidSessionCode(code)) return null;
      return Lobby_Advert(
        code: code,
        hostName: cleanPlayerName(json["host"]?.toString() ?? ""),
        address: address,
        port: (json["port"] as num?)?.toInt() ?? multiplayerPort,
        players: (json["players"] as num?)?.toInt() ?? 1,
        maxPlayers: (json["maxPlayers"] as num?)?.toInt() ?? 8,
        title: json["title"]?.toString() ?? "",
      );
    } catch (_) {
      return null;
    }
  }
}

/// Finds lobbies on the same Wi-Fi without typing addresses: a phone hosting a lobby [advertise]s it
/// with a small UDP broadcast every second, and phones looking for one [discover] them.
///
/// Best effort: some networks (guest Wi-Fi, client isolation) block broadcasts, and iOS only allows them
/// with Apple's multicast entitlement, so always offer joining by code and address as well.
class Lobby_Beacon {
  Lobby_Beacon({ required this.app, this.port = lobbyBeaconPort, this.interval = const Duration(seconds: 1), this.expireAfter = const Duration(seconds: 4) });

  /// Only announcements from the same app are listed.
  final String app;
  final int port;
  final Duration interval;
  /// A lobby that hasn't been heard from for this long is dropped from [discover]'s list.
  final Duration expireAfter;

  RawDatagramSocket? _sender;
  Timer? _timer;
  Lobby_Advert? _advert;
  List<InternetAddress> _targets = <InternetAddress>[];

  bool get isAdvertising => _sender != null;

  /// Starts (or updates) announcing [advert]. False if this network won't allow it.
  Future<bool> advertise(Lobby_Advert advert) async {
    _advert = advert;
    if (_sender != null) return true;
    try {
      final RawDatagramSocket socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      socket.broadcastEnabled = true;
      _sender = socket;
      _targets = <InternetAddress>[
        InternetAddress("255.255.255.255"),
        for (final String local in await localAddresses()) // and each subnet's own broadcast address (assuming /24), which some routers prefer
          if (local.split(".").length == 4) InternetAddress("${local.substring(0, local.lastIndexOf("."))}.255"),
      ];
      _timer = Timer.periodic(interval, (_) => _announce());
      _announce();
      return true;
    } catch (_) {
      await stopAdvertising();
      return false;
    }
  }

  Future<void> stopAdvertising() async {
    _timer?.cancel();
    _timer = null;
    _sender?.close();
    _sender = null;
    _advert = null;
  }

  void _announce() {
    final RawDatagramSocket? socket = _sender;
    final Lobby_Advert? advert = _advert;
    if (socket == null || advert == null) return;
    final List<int> bytes = utf8.encode(jsonEncode(<String, dynamic>{ ...advert.toJson(), "app": app }));
    for (final InternetAddress target in _targets) {
      try {
        socket.send(bytes, target, port);
      } catch (_) { }
    }
  }

  /// Lobbies being announced nearby, as a fresh list whenever one appears, changes or goes quiet.
  /// Listen to start looking, cancel to stop. Emits an error if the port can't be opened.
  Stream<List<Lobby_Advert>> discover() {
    late final StreamController<List<Lobby_Advert>> controller;
    RawDatagramSocket? socket;
    Timer? sweep;
    final Map<String, (Lobby_Advert, DateTime)> heard = <String, (Lobby_Advert, DateTime)>{};

    void publish() {
      if (controller.isClosed) return;
      final List<Lobby_Advert> lobbies = <Lobby_Advert>[ for (final entry in heard.values) entry.$1 ]
        ..sort((a, b) => a.hostName.toLowerCase().compareTo(b.hostName.toLowerCase()));
      controller.add(lobbies);
    }

    controller = StreamController<List<Lobby_Advert>>(
      onListen: () async {
        try {
          final RawDatagramSocket bound = await RawDatagramSocket.bind(InternetAddress.anyIPv4, port, reuseAddress: true);
          socket = bound;
          bound.listen((RawSocketEvent event) {
            if (event != RawSocketEvent.read) return;
            final Datagram? datagram = bound.receive();
            if (datagram == null) return;
            final Lobby_Advert? advert = Lobby_Advert.tryParse(datagram.data, datagram.address.address, app);
            if (advert == null) return;
            heard["${advert.address}:${advert.port}/${advert.code}"] = (advert, DateTime.now());
            publish();
          });
          sweep = Timer.periodic(const Duration(seconds: 1), (_) {
            final DateTime now = DateTime.now();
            final int before = heard.length;
            heard.removeWhere((key, value) => now.difference(value.$2) > expireAfter);
            if (heard.length != before) publish();
          });
          publish(); // nothing yet
        } catch (error) {
          if (!controller.isClosed) controller.addError(error);
        }
      },
      onCancel: () {
        sweep?.cancel();
        socket?.close();
      },
    );
    return controller.stream;
  }

  Future<void> dispose() => stopAdvertising();

  /// This device's IPv4 addresses on the local network, the most likely Wi-Fi address first
  /// (192.168.x.x, then 10.x.x.x, then 172.16-31.x.x). Empty if they can't be listed.
  static Future<List<String>> localAddresses() async {
    try {
      final List<NetworkInterface> interfaces = await NetworkInterface.list(type: InternetAddressType.IPv4, includeLoopback: false);
      final List<String> addresses = <String>[
        for (final NetworkInterface adapter in interfaces)
          for (final InternetAddress address in adapter.addresses) address.address,
      ];
      addresses.sort((a, b) => _rank(a).compareTo(_rank(b)));
      return addresses;
    } catch (_) {
      return const <String>[];
    }
  }

  static int _rank(String address) {
    if (address.startsWith("192.168.")) return 0;
    if (address.startsWith("10.")) return 1;
    final List<String> parts = address.split(".");
    final int second = (parts.length == 4) ? int.tryParse(parts[1]) ?? 0 : 0;
    if (address.startsWith("172.") && second >= 16 && second <= 31) return 2;
    if (address.startsWith("169.254.")) return 4; // link-local: no DHCP
    return 3;
  }
}
