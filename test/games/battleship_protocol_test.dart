import 'dart:async';
import 'dart:convert';
import 'dart:math';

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

String _invite(String gameId) => 'MB:I:$gameId:abcdef12:aW52aXRlcg';

IncomingMeshDm _confirm(String gameId) =>
    IncomingMeshDm(senderId: 'chan:test', text: 'MB:C:$gameId:c2VsZg');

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
      IncomingMeshDm(senderId: 'chan:test', text: _invite('game1')),
    );
    await controller.acceptInvite();
    await controller.handleIncomingMessage(_confirm('game1'));

    controller.phase = MatchPhase.enemyTurn;
    await controller.handleIncomingMessage(
      IncomingMeshDm(senderId: 'chan:test', text: 'MB:S:game1:7:0'),
    );
    final firstResultCount = transport.sent
        .where((message) => message.text.startsWith('MB:R:game1:7:'))
        .length;
    expect(firstResultCount, 1);

    await controller.handleIncomingMessage(
      IncomingMeshDm(senderId: 'chan:test', text: 'MB:S:game1:7:0'),
    );
    final duplicateResultCount = transport.sent
        .where((message) => message.text.startsWith('MB:R:game1:7:'))
        .length;
    expect(duplicateResultCount, 2);
  });

  test(
    'miss changes shooter to enemy turn and hit keeps shooter turn',
    () async {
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
        IncomingMeshDm(senderId: 'chan:test', text: 'MB:R:game1:1:0:M'),
      );
      expect(controller.phase, MatchPhase.enemyTurn);

      controller.phase = MatchPhase.myTurn;
      await controller.fireAt(0, 1);
      await controller.handleIncomingMessage(
        IncomingMeshDm(senderId: 'chan:test', text: 'MB:R:game1:2:1:H'),
      );
      expect(controller.phase, MatchPhase.myTurn);
    },
  );

  test('incoming hit keeps the shooter turn and incoming miss passes it', () async {
    final transport = _FakeBattleshipTransport();
    addTearDown(transport.dispose);
    final controller = BattleshipController(
      transport: transport,
      opponentId: 'chan:test',
    );
    addTearDown(controller.dispose);

    await controller.handleIncomingMessage(
      IncomingMeshDm(senderId: 'chan:test', text: _invite('game2')),
    );
    await controller.acceptInvite();
    expect(controller.phase, MatchPhase.waitingAck);
    await controller.handleIncomingMessage(_confirm('game2'));
    expect(controller.phase, MatchPhase.enemyTurn);

    final shipCell = controller.myShips.first.cells.first;
    await controller.handleIncomingMessage(
      IncomingMeshDm(
        senderId: 'chan:test',
        text:
            'MB:S:game2:1:${shipCell.x * BattleshipController.gridSize + shipCell.y}',
      ),
    );
    expect(controller.phase, MatchPhase.enemyTurn);
    expect(controller.shotsReceived, 1);

    final singleCellShip = controller.myShips
        .firstWhere((ship) => ship.cells.length == 1)
        .cells
        .single;
    await controller.handleIncomingMessage(
      IncomingMeshDm(
        senderId: 'chan:test',
        text:
            'MB:S:game2:2:${singleCellShip.x * BattleshipController.gridSize + singleCellShip.y}',
      ),
    );
    expect(controller.phase, MatchPhase.enemyTurn);
    expect(controller.shotsReceived, 2);

    final missCell =
        [
          for (var r = 0; r < BattleshipController.gridSize; r++)
            for (var c = 0; c < BattleshipController.gridSize; c++)
              Point<int>(r, c),
        ].firstWhere(
          (point) => controller.myBoard[point.x][point.y] == CellState.empty,
        );
    await controller.handleIncomingMessage(
      IncomingMeshDm(
        senderId: 'chan:test',
        text:
            'MB:S:game2:3:${missCell.x * BattleshipController.gridSize + missCell.y}',
      ),
    );
    expect(controller.phase, MatchPhase.myTurn);
    expect(controller.shotsReceived, 3);
  });

  test('accepted channel opponent can send the first shot', () async {
    final transport = _FakeBattleshipTransport();
    addTearDown(transport.dispose);
    final controller = BattleshipController(
      transport: transport,
      opponentId: '',
    );
    addTearDown(controller.dispose);

    await controller.inviteOpponent();
    final gameId = controller.gameId!;
    await controller.handleIncomingMessage(
      IncomingMeshDm(
        senderId: 'chan:test',
        text:
            'MB:A:$gameId:${base64Url.encode(utf8.encode('opponent')).replaceAll('=', '')}',
      ),
    );

    expect(controller.phase, MatchPhase.myTurn);
    expect(controller.opponentId, 'chan:test');
    controller.phase = MatchPhase.enemyTurn;
    await controller.handleIncomingMessage(
      IncomingMeshDm(senderId: 'chan:test', text: 'MB:S:$gameId:1:0'),
    );
    expect(controller.shotsReceived, 1);
  });
}
