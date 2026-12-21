import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';

import 'battleship_transport.dart';
import 'mesh_game_transport.dart';

enum CellState { empty, ship, miss, hit, sunk }
enum ShotResult { miss, hit, sunk }
enum MatchPhase { idle, invited, waitingAck, myTurn, enemyTurn, finished }

class ShipPlacement {
  final String id;
  final List<Point<int>> cells;
  final Set<Point<int>> hits = {};

  ShipPlacement(this.id, this.cells);

  bool get isSunk => hits.length == cells.length;
}

class BattleshipController extends ChangeNotifier {
  static const int gridSize = 10;
  static const List<int> fleetSizes = [4, 3, 3, 2, 2, 2, 1, 1, 1, 1];
  static const int totalFleetCells = 20;

  final MeshGameTransport transport;
  String opponentId;

  StreamSubscription<IncomingMeshDm>? _sub;

  String? gameId;
  MatchPhase phase = MatchPhase.idle;
  int _outgoingSeq = 0;
  final Set<int> _seenEnemySeq = {};

  List<List<CellState>> myBoard = _emptyBoard();
  List<List<CellState>> enemyBoard = _emptyBoard();
  List<ShipPlacement> myShips = [];
  String? _myBoardSalt;
  String? _enemyCommitHash;
  String statusText = 'Готово к бою';
  int? _lastShotSeq;
  int? _lastShotRow;
  int? _lastShotCol;
  DateTime? _lastShotAt;

  int? get lastShotSeq => _lastShotSeq;
  int? get lastShotRow => _lastShotRow;
  int? get lastShotCol => _lastShotCol;
  DateTime? get lastShotAt => _lastShotAt;
  String? _pendingGgGameId;
  int _pendingGgRetries = 0;
  bool _isSendingShot = false;

  bool get canClaimVictoryByBoard {
    var marked = 0;
    for (final row in enemyBoard) {
      for (final cell in row) {
        if (cell == CellState.hit || cell == CellState.sunk) marked++;
      }
    }
    return marked >= totalFleetCells && phase != MatchPhase.finished;
  }

  BattleshipController({required this.transport, required this.opponentId}) {
    randomizeFleet();
    _sub = transport.incomingDirectMessages.listen(_onMessage);
  }

  Future<void> handleIncomingMessage(IncomingMeshDm msg) => _onMessage(msg);

  static List<List<CellState>> _emptyBoard() =>
      List.generate(gridSize, (_) => List.filled(gridSize, CellState.empty));

  void randomizeFleet() {
    final rng = Random();
    myBoard = _emptyBoard();
    myShips = [];

    for (var i = 0; i < fleetSizes.length; i++) {
      final len = fleetSizes[i];
      bool placed = false;
      for (int attempt = 0; attempt < 500 && !placed; attempt++) {
        final horizontal = rng.nextBool();
        final r0 = rng.nextInt(gridSize);
        final c0 = rng.nextInt(gridSize);
        final cells = <Point<int>>[];

        for (int k = 0; k < len; k++) {
          final r = r0 + (horizontal ? 0 : k);
          final c = c0 + (horizontal ? k : 0);
          if (r >= gridSize || c >= gridSize) {
            cells.clear();
            break;
          }
          cells.add(Point(r, c));
        }
        if (cells.isEmpty || !_canPlace(cells)) continue;

        for (final p in cells) {
          myBoard[p.x][p.y] = CellState.ship;
        }
        myShips.add(ShipPlacement('s$i', cells));
        placed = true;
      }
    }
    notifyListeners();
  }

  bool _canPlace(List<Point<int>> cells) {
    final target = cells.toSet();
    for (final p in cells) {
      for (int dr = -1; dr <= 1; dr++) {
        for (int dc = -1; dc <= 1; dc++) {
          final nr = p.x + dr;
          final nc = p.y + dc;
          if (nr < 0 || nr >= gridSize || nc < 0 || nc >= gridSize) continue;
          final np = Point(nr, nc);
          if (!target.contains(np) && myBoard[nr][nc] == CellState.ship) {
            return false;
          }
        }
      }
    }
    return true;
  }

  String _computeCommitHash() {
    _myBoardSalt ??= Random().nextInt(1 << 31).toRadixString(16);
    final payload = jsonEncode({
      'salt': _myBoardSalt,
      'ships': myShips
          .map((s) => s.cells.map((p) => [p.x, p.y]).toList())
          .toList(),
    });
    return sha256.convert(utf8.encode(payload)).toString().substring(0, 12);
  }

  Future<void> inviteOpponent() async {
    final rawId = DateTime.now().millisecondsSinceEpoch.toRadixString(36);
    gameId = rawId.length > 6 ? rawId.substring(rawId.length - 6) : rawId;
    enemyBoard = _emptyBoard();
    _outgoingSeq = 0;
    _seenEnemySeq.clear();
    _pendingGgGameId = null;
    _pendingGgRetries = 0;
    _isSendingShot = false;
    phase = MatchPhase.waitingAck;
    statusText = 'Приглашение отправлено по LoRa...';
    notifyListeners();

    final fullHash = _computeCommitHash();
    final shortHash = fullHash.length > 8 ? fullHash.substring(0, 8) : fullHash;
    await transport.sendDirectMessage(
      peerId: opponentId,
      text: 'MB:I:$gameId:$shortHash',
    );
  }

  Future<void> acceptInvite() async {
    if (gameId == null) return;
    enemyBoard = _emptyBoard();
    _outgoingSeq = 0;
    _seenEnemySeq.clear();
    phase = MatchPhase.enemyTurn;
    statusText = 'Принято. Ждём первый ход соперника...';
    notifyListeners();

    _pendingGgGameId = null;
    _pendingGgRetries = 0;
    _isSendingShot = false;
    await transport.sendDirectMessage(
      peerId: opponentId,
      text: 'MB:A:$gameId',
    );
  }

  Future<void> fireAt(int r, int c) async {
    if (_isSendingShot || phase != MatchPhase.myTurn || gameId == null) return;
    final current = enemyBoard[r][c];
    if (current != CellState.empty) return;

    _isSendingShot = true;
    final seq = ++_outgoingSeq;
    phase = MatchPhase.waitingAck;
    statusText = 'Выстрел в (${r + 1}, ${c + 1})...';
    notifyListeners();

    if (opponentId.isEmpty) {
      final fallbackPeer = _fallbackOpponentId();
      if (fallbackPeer != null && fallbackPeer.isNotEmpty) {
        opponentId = fallbackPeer;
      } else {
        _isSendingShot = false;
        phase = MatchPhase.myTurn;
        statusText = 'Нет ID соперника для отправки хода';
        notifyListeners();
        return;
      }
    }
    _lastShotSeq = seq;
    _lastShotRow = r;
    _lastShotCol = c;
    _lastShotAt = DateTime.now();

    final idx = r * gridSize + c;
    try {
      await transport.sendDirectMessage(
        peerId: opponentId,
        text: 'MB:S:$gameId:$seq:$idx',
      );
    } finally {
      _isSendingShot = false;
    }
  }

  Future<void> retryLastShot() async {
    if (_isSendingShot || phase != MatchPhase.waitingAck || gameId == null) return;
    final seq = _lastShotSeq;
    final r = _lastShotRow;
    final c = _lastShotCol;
    if (seq == null || r == null || c == null) return;

    if (opponentId.isEmpty) {
      final fallbackPeer = _fallbackOpponentId();
      if (fallbackPeer != null && fallbackPeer.isNotEmpty) {
        opponentId = fallbackPeer;
      } else {
        return;
      }
    }
    _isSendingShot = true;
    _lastShotAt = DateTime.now();
    statusText = 'Повтор отправки выстрела (${r + 1}, ${c + 1})...';
    notifyListeners();

    final idx = r * gridSize + c;
    try {
      await transport.sendDirectMessage(
        peerId: opponentId,
        text: 'MB:S:$gameId:$seq:$idx',
      );
    } finally {
      _isSendingShot = false;
    }
  }

  String? _fallbackOpponentId() {
    if (transport is BattleshipTransport) {
      final ch = (transport as BattleshipTransport).channelId.trim();
      if (ch.isNotEmpty) return ch.startsWith('chan:') ? ch : 'chan:$ch';
    }
    return null;
  }

  Future<void> _onMessage(IncomingMeshDm msg) async {
    final raw = msg.text.trim();
    List<String> parts;
    String cmd;
    String incomingGameId;

    if (raw.startsWith('MB:')) {
      parts = raw.split(':');
      if (parts.length < 3) return;
      cmd = switch (parts[1]) {
        'I' => 'INV',
        'A' => 'ACC',
        'S' => 'SHOT',
        'R' => 'RES',
        'G' => 'GG',
        'F' => 'FF',
        _ => parts[1],
      };
      incomingGameId = parts[2];
    } else {
      parts = raw.split('|');
      if (parts.length < 3 || parts[0] != 'MB') return;
      cmd = parts[1];
      incomingGameId = parts[2];
    }

    final canAcceptInvite =
        cmd == 'INV' &&
        (opponentId.isEmpty ||
            phase == MatchPhase.idle ||
            phase == MatchPhase.invited ||
            phase == MatchPhase.finished);

    if (canAcceptInvite) {
      opponentId = msg.senderId;
    } else if (opponentId.isNotEmpty && msg.senderId != opponentId && cmd != 'INV') {
      return;
    }

    if (cmd == 'INV' && parts.length >= 4) {
      gameId = incomingGameId;
      _enemyCommitHash = parts[3];
      _seenEnemySeq.clear();
      _lastShotSeq = null;
      _lastShotRow = null;
      _lastShotCol = null;
      _lastShotAt = null;
      _isSendingShot = false;
      _pendingGgGameId = null;
      _pendingGgRetries = 0;
      phase = MatchPhase.invited;
      statusText = 'Входящий вызов на Морской бой';
      notifyListeners();
      return;
    }

    if (incomingGameId != gameId && cmd != 'GG' && cmd != 'FF') return;

    if (cmd == 'ACC') {
      if (phase == MatchPhase.waitingAck || phase == MatchPhase.invited) {
        phase = MatchPhase.myTurn;
        statusText = 'Соперник готов. Ваш ход!';
        notifyListeners();
      }
    } else if (cmd == 'SHOT' && parts.length >= 5) {
      if (phase == MatchPhase.finished) return;
      final seq = int.tryParse(parts[3]) ?? -1;
      if (_seenEnemySeq.contains(seq)) return;
      _seenEnemySeq.add(seq);

      int r;
      int c;
      if (parts[4].contains(',')) {
        final coords = parts[4].split(',');
        r = int.parse(coords[0]);
        c = int.parse(coords[1]);
      } else {
        final idx = int.parse(parts[4]);
        r = idx ~/ gridSize;
        c = idx % gridSize;
      }

      final res = _applyIncomingShot(r, c);
      final code = switch (res) {
        ShotResult.miss => 'M',
        ShotResult.hit => 'H',
        ShotResult.sunk => 'S',
      };
      final idx = r * gridSize + c;

      try {
        await transport.sendDirectMessage(
          peerId: opponentId,
          text: 'MB:R:$gameId:$seq:$idx:$code',
        );
      } catch (_) {}

      if (myShips.every((s) => s.isSunk)) {
        _pendingGgGameId = gameId;
        _pendingGgRetries = 1;
        try {
          await transport.sendDirectMessage(
            peerId: opponentId,
            text: 'MB:G:$gameId',
          );
        } catch (_) {}
        phase = MatchPhase.finished;
        statusText = 'Поражение: весь флот потерян';
      } else if (_pendingGgGameId != null && _pendingGgRetries < 2) {
        _pendingGgRetries++;
        try {
          await transport.sendDirectMessage(
            peerId: opponentId,
            text: 'MB:G:$_pendingGgGameId',
          );
        } catch (_) {}
      } else if (phase != MatchPhase.waitingAck) {
        phase = MatchPhase.myTurn;
        statusText = 'Ход соперника: ${res.name}. Ваш ход!';
      }
      notifyListeners();
    } else if (cmd == 'RES' && parts.length >= 6) {
      final seq = int.tryParse(parts[3]);
      if (_lastShotSeq != null && seq != null && seq != _lastShotSeq) {
        return;
      }

      int r;
      int c;
      if (parts[4].contains(',')) {
        final coords = parts[4].split(',');
        r = int.parse(coords[0]);
        c = int.parse(coords[1]);
      } else {
        final idx = int.parse(parts[4]);
        r = idx ~/ gridSize;
        c = idx % gridSize;
      }
      final code = parts[5];

      _lastShotSeq = null;
      _lastShotRow = null;
      _lastShotCol = null;
      _lastShotAt = null;
      _isSendingShot = false;
      enemyBoard[r][c] = switch (code) {
        'M' => CellState.miss,
        'S' => CellState.sunk,
        _ => CellState.hit,
      };

      if (canClaimVictoryByBoard) {
        phase = MatchPhase.finished;
        statusText = 'Победа! (hash соперника: ${_enemyCommitHash ?? "-"})';
      } else if (code == 'M') {
        phase = MatchPhase.enemyTurn;
        statusText = 'Мимо. Ход соперника...';
      } else {
        phase = MatchPhase.myTurn;
        statusText =
            code == 'S' ? 'Потопил! Стреляйте ещё' : 'Попадание! Стреляйте ещё';
      }
      notifyListeners();
    } else if (cmd == 'GG') {
      if (phase == MatchPhase.idle) return;
      _lastShotSeq = null;
      _lastShotRow = null;
      _lastShotCol = null;
      _lastShotAt = null;
      _isSendingShot = false;
      phase = MatchPhase.finished;
      statusText = 'Победа! (hash соперника: ${_enemyCommitHash ?? "-"})';
      notifyListeners();
    } else if (cmd == 'FF') {
      _lastShotSeq = null;
      _lastShotRow = null;
      _lastShotCol = null;
      _lastShotAt = null;
      _isSendingShot = false;
      phase = MatchPhase.finished;
      statusText = 'Победа: соперник сдался';
      notifyListeners();
    }
  }

  Future<void> forfeitGame() async {
    final currentGameId = gameId;
    _lastShotSeq = null;
    _lastShotRow = null;
    _lastShotCol = null;
    _lastShotAt = null;

    if (currentGameId != null && phase != MatchPhase.idle && phase != MatchPhase.finished) {
      final peer = opponentId.isNotEmpty ? opponentId : _fallbackOpponentId();
      if (peer != null && peer.isNotEmpty) {
        opponentId = peer;
        try {
          await transport.sendDirectMessage(
            peerId: peer,
            text: 'MB:F:$currentGameId',
          );
        } catch (_) {}
      }
    }

    phase = MatchPhase.finished;
    statusText = 'Вы вышли из партии';
    notifyListeners();
  }

  ShotResult _applyIncomingShot(int r, int c) {
    final cell = myBoard[r][c];
    if (cell != CellState.ship) {
      if (cell == CellState.empty) myBoard[r][c] = CellState.miss;
      return ShotResult.miss;
    }

    myBoard[r][c] = CellState.hit;
    for (final ship in myShips) {
      if (ship.cells.any((p) => p.x == r && p.y == c)) {
        ship.hits.add(Point(r, c));
        if (ship.isSunk) {
          for (final p in ship.cells) {
            myBoard[p.x][p.y] = CellState.sunk;
          }
          return ShotResult.sunk;
        }
        return ShotResult.hit;
      }
    }
    return ShotResult.hit;
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }
}

