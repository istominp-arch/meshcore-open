import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/games/battleship/battleship_game.dart';
import 'package:meshcore_open/games/battleship/mesh_game_transport.dart';

class _FakeBattleshipTransport implements MeshGameTransport {
  final StreamController<IncomingMeshDm> incoming =
      StreamController<IncomingMeshDm>.broadcast();
  final List<({String peerId, String text})> sent = [];

  @override
  String get localPeerId => 'self';

  @override
  Stream<IncomingMeshDm> get incomingDirectMessages => incoming.stream;

  @override
  Future<void> sendDirectMessage({
    required String peerId,
    required String text,
  }) async {
    sent.add((peerId: peerId, text: text));
  }

  void dispose() => incoming.close();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('duplicate shot sequence re-sends the stored result', () async {
    final transport = _FakeBattleshipTransport();
    addTearDown(transport.dispose);
    final controller = BattleshipController(
      transport: transport,
      opponentId: 'chan:test',
    );
    addTearDown(controller.dispose);

    await controller.handleIncomingMessage(
      IncomingMeshDm(
        senderId: 'chan:test',
        text: 'MB:I:game1:abcdef12',
      ),
    );
    await controller.acceptInvite();

    controller.phase = MatchPhase.enemyTurn;
    await controller.handleIncomingMessage(
      IncomingMeshDm(
        senderId: 'chan:test',
        text: 'MB:S:game1:7:0',
      ),
    );
    final firstResultCount = transport.sent
        .where((message) => message.text.startsWith('MB:R:game1:7:'))
        .length;
    expect(firstResultCount, 1);

    await controller.handleIncomingMessage(
      IncomingMeshDm(
        senderId: 'chan:test',
        text: 'MB:S:game1:7:0',
      ),
    );
    final duplicateResultCount = transport.sent
        .where((message) => message.text.startsWith('MB:R:game1:7:'))
        .length;
    expect(duplicateResultCount, 2);
  });

  test('miss changes shooter to enemy turn and hit keeps shooter turn', () async {
    final transport = _FakeBattleshipTransport();
    addTearDown(transport.dispose);
    final controller = BattleshipController(
      transport: transport,
      opponentId: 'chan:test',
    );
    addTearDown(controller.dispose);

    controller.gameId = 'game1';
    controller.phase = MatchPhase.myTurn;
    await controller.fireAt(0, 0);

    await controller.handleIncomingMessage(
      IncomingMeshDm(
        senderId: 'chan:test',
        text: 'MB:R:game1:1:0:M',
      ),
    );
    expect(controller.phase, MatchPhase.enemyTurn);

    controller.phase = MatchPhase.myTurn;
    await controller.fireAt(0, 1);
    await controller.handleIncomingMessage(
      IncomingMeshDm(
        senderId: 'chan:test',
        text: 'MB:R:game1:2:1:H',
      ),
    );
    expect(controller.phase, MatchPhase.myTurn);
  });
}
