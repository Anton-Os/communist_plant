import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';

import 'package:communist_plant/services/multiplayer/lobby_beacon.dart';
import 'package:communist_plant/services/multiplayer/multiplayer_client.dart';
import 'package:communist_plant/services/multiplayer/multiplayer_protocol.dart';
import 'package:communist_plant/services/multiplayer/multiplayer_server.dart';

/// Real sockets on this machine: a Multiplayer_Server on a free loopback port and a few clients.
void main() {
  group('Protocol', () {
    test('session codes are readable and normalize', () {
      final Random random = Random(7);
      for (int i = 0; i < 200; i++) {
        final String code = newSessionCode(random);
        expect(isValidSessionCode(code), isTrue, reason: code);
        expect(code.contains(RegExp(r'[IO01]')), isFalse, reason: code);
      }
      expect(normalizeSessionCode(' k7m-2qx '), 'K7M2QX');
      expect(isValidSessionCode('K7M2QX'), isTrue);
      expect(isValidSessionCode('K7M2Q'), isFalse);
      expect(isValidSessionCode('K7M2Q0'), isFalse);
    });

    test('server addresses can be typed loosely', () {
      expect(multiplayerUri('10.0.0.92').toString(), 'ws://10.0.0.92:8787/ws');
      expect(multiplayerUri('10.0.0.92:9000').toString(), 'ws://10.0.0.92:9000/ws');
      expect(multiplayerUri('http://lobby.local:8787').toString(), 'ws://lobby.local:8787/ws');
      expect(multiplayerUri('wss://lobby.example.com').toString(), 'wss://lobby.example.com:443/ws');
      expect(multiplayerUri('ws://10.0.0.92:8787/ws').toString(), 'ws://10.0.0.92:8787/ws');
      expect(multiplayerUri('   '), isNull);
      expect(describeServer(multiplayerUri('10.0.0.92')!), '10.0.0.92:8787');
    });

    test('players and sessions survive a round trip; names and chat are tidied', () {
      final Player_Info player = Player_Info(id: 'p1', name: '  Sam   the   Brave  ', look: {'avatar': 'Boy'}, isReady: true, state: {'x': 1.5});
      final Player_Info copy = Player_Info.fromJson(player.toJson());
      expect(copy.name, 'Sam the Brave');
      expect(copy.look['avatar'], 'Boy');
      expect(copy.isReady, isTrue);
      expect(copy.state['x'], 1.5);
      final Session_Info session = Session_Info(code: 'K7M2QX', hostId: 'p1', maxPlayers: 4, players: {'p1': player}, meta: {'title': 'Lobby'});
      final Session_Info back = Session_Info.fromJson(session.toJson());
      expect(back.code, 'K7M2QX');
      expect(back.host?.name, 'Sam the Brave');
      expect(back.meta['title'], 'Lobby');
      expect(Player_Info(name: '').name, 'Player');
      expect(Player_Info(name: 'x' * 60).name.length, maxNameLength);
      expect(cleanChatText('y' * 400).length, maxChatLength);
      expect(decodeMessage('not json'), isNull);
      expect(decodeMessage('{"no":"type"}'), isNull);
      expect(decodeMessage(encodeMessage(Message_Type.ping))?['type'], Message_Type.ping);
    });

    test('lobby adverts only come from the same app', () {
      final List<int> bytes = '{"app":"dolittle","code":"k7m2qx","host":"Sam","port":8787,"players":2,"maxPlayers":4}'.codeUnits;
      final Lobby_Advert? advert = Lobby_Advert.tryParse(bytes, '192.168.1.23', 'dolittle');
      expect(advert?.code, 'K7M2QX');
      expect(advert?.serverAddress, '192.168.1.23:8787');
      expect(advert?.players, 2);
      expect(Lobby_Advert.tryParse(bytes, '192.168.1.23', 'other_app'), isNull);
      expect(Lobby_Advert.tryParse('garbage'.codeUnits, '192.168.1.23', 'dolittle'), isNull);
    });
  });

  group('Server and clients', () {
    late Multiplayer_Server server;
    late String address;
    final List<Multiplayer_Client> clients = <Multiplayer_Client>[];

    Multiplayer_Client newClient() {
      final Multiplayer_Client client = Multiplayer_Client(timeout: const Duration(seconds: 3));
      clients.add(client);
      return client;
    }

    /// The next [kind] event on [client] (listen before doing the thing that causes it).
    Future<Multiplayer_Event> next(Multiplayer_Client client, Multiplayer_Event_Kind kind) =>
      client.events.firstWhere((event) => event.kind == kind).timeout(const Duration(seconds: 3));

    setUp(() async {
      server = Multiplayer_Server(maxPlayers: 3);
      final int port = await server.start(address: InternetAddress.loopbackIPv4, port: 0);
      address = '127.0.0.1:$port';
    });

    tearDown(() async {
      for (final Multiplayer_Client client in clients) await client.dispose();
      clients.clear();
      await server.stop();
    });

    test('a host opens a lobby and a friend joins with the code', () async {
      final Multiplayer_Client host = newClient(), friend = newClient();
      final Session_Info lobby = await host.create(address, Player_Info(name: 'Sam', look: {'avatar': 'Boy'}), meta: {'title': "Sam's apartment"});
      expect(isValidSessionCode(lobby.code), isTrue);
      expect(host.isHost, isTrue);
      expect(host.me?.name, 'Sam');
      expect(server.sessionCount, 1);

      final Future<Multiplayer_Event> joined = next(host, Multiplayer_Event_Kind.joined);
      final Session_Info seen = await friend.join(address, lobby.code.toLowerCase(), Player_Info(name: 'Alex', look: {'avatar': 'Alien'}));
      expect(seen.players.length, 2);
      expect(seen.meta['title'], "Sam's apartment");
      expect(friend.isHost, isFalse);
      expect(friend.others.single.name, 'Sam');
      final Multiplayer_Event event = await joined;
      expect(event.player?.name, 'Alex');
      expect(host.others.single.look['avatar'], 'Alien');
      expect(server.playerCount, 2);
    });

    test('positions and chat reach everyone; the next player takes over when the host leaves', () async {
      final Multiplayer_Client host = newClient(), friend = newClient(), third = newClient();
      final Session_Info lobby = await host.create(address, Player_Info(name: 'Sam'));
      await friend.join(address, lobby.code, Player_Info(name: 'Alex'));
      await third.join(address, lobby.code, Player_Info(name: 'Jo'));

      final Future<Multiplayer_Event> moved = next(host, Multiplayer_Event_Kind.state);
      friend.sendState({'x': 4.5, 'y': 7.25, 'pose': 'RWalk'});
      final Multiplayer_Event state = await moved;
      expect(state.playerId, friend.myId);
      expect(state.state?['x'], 4.5);
      expect(host.session!.players[friend.myId]!.state['pose'], 'RWalk');

      final Future<Multiplayer_Event> heardByThird = next(third, Multiplayer_Event_Kind.chat);
      final Future<Multiplayer_Event> echoed = next(host, Multiplayer_Event_Kind.chat);
      expect(host.chat('  hi   everyone  '), isTrue);
      expect((await heardByThird).chat?.text, 'hi everyone');
      expect((await echoed).chat?.name, 'Sam');

      final Future<Multiplayer_Event> ready = next(host, Multiplayer_Event_Kind.updated);
      third.setReady(true);
      expect((await ready).player?.isReady, isTrue);

      final Future<Multiplayer_Event> left = next(friend, Multiplayer_Event_Kind.left);
      final Future<Multiplayer_Event> newHost = next(friend, Multiplayer_Event_Kind.hostChanged);
      await host.leave();
      expect((await left).player?.name, 'Sam');
      expect((await newHost).playerId, friend.myId); // Alex has been there longest
      expect(friend.isHost, isTrue);
      expect(friend.session!.players.length, 2);

      final Future<Multiplayer_Event> started = next(third, Multiplayer_Event_Kind.started);
      expect(friend.start('street_walk', options: {'level': 'street'}), isTrue);
      final Multiplayer_Event start = await started;
      expect(start.activity, 'street_walk');
      expect(start.options?['level'], 'street');
    });

    test('a newcomer sees where everyone already is', () async {
      final Multiplayer_Client host = newClient(), friend = newClient();
      final Session_Info lobby = await host.create(address, Player_Info(name: 'Sam'));
      host.sendState({'x': 2.0, 'y': 3.0});
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final Session_Info seen = await friend.join(address, lobby.code, Player_Info(name: 'Alex'));
      expect(seen.host?.state['x'], 2.0);
    });

    test('wrong codes, full lobbies and non-hosts are refused', () async {
      final Multiplayer_Client host = newClient();
      final Session_Info lobby = await host.create(address, Player_Info(name: 'Sam'), maxPlayers: 2);
      await expectLater(newClient().join(address, 'ZZZZZZ', Player_Info(name: 'Lost')),
        throwsA(isA<Multiplayer_Exception>().having((e) => e.code, 'code', Multiplayer_Error.noSession)));
      await expectLater(newClient().join(address, 'nope', Player_Info(name: 'Lost')),
        throwsA(isA<Multiplayer_Exception>().having((e) => e.code, 'code', Multiplayer_Error.badCode)));

      final Multiplayer_Client friend = newClient();
      await friend.join(address, lobby.code, Player_Info(name: 'Alex'));
      await expectLater(newClient().join(address, lobby.code, Player_Info(name: 'Late')),
        throwsA(isA<Multiplayer_Exception>().having((e) => e.code, 'code', Multiplayer_Error.full)));

      expect(friend.start('anything'), isFalse); // not the host
      expect(friend.kick(host.myId!), isFalse);
    });

    test('nobody is listening at a wrong address', () async {
      final ServerSocket closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final int unused = closed.port;
      await closed.close();
      await expectLater(newClient().create('127.0.0.1:$unused', Player_Info(name: 'Sam')),
        throwsA(isA<Multiplayer_Exception>().having((e) => e.code, 'code', Multiplayer_Error.unreachable)));
    });

    test('the host can remove a player, and stopping the server ends the lobby for everyone', () async {
      final Multiplayer_Client host = newClient(), friend = newClient(), third = newClient();
      final Session_Info lobby = await host.create(address, Player_Info(name: 'Sam'));
      await friend.join(address, lobby.code, Player_Info(name: 'Alex'));
      await third.join(address, lobby.code, Player_Info(name: 'Jo'));

      final Future<Multiplayer_Event> removed = next(friend, Multiplayer_Event_Kind.disconnected);
      final Future<Multiplayer_Event> gone = next(host, Multiplayer_Event_Kind.left);
      expect(host.kick(friend.myId!), isTrue);
      expect((await removed).code, Multiplayer_Error.kicked);
      expect((await gone).message, 'kicked');
      expect(friend.isInSession, isFalse);

      final Future<Multiplayer_Event> closed = next(third, Multiplayer_Event_Kind.disconnected);
      await server.stop();
      expect((await closed).code, Multiplayer_Error.serverClosed);
      expect(third.session, isNull);
    });
  });
}
