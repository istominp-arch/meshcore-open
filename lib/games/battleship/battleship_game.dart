import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';

import 'battleship_transport.dart';
import 'mesh_game_transport.dart';
import '../../storage/prefs_manager.dart';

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
  int shotsFired = 0;
  int shotsReceived = 0;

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
  bool get awaitingInviteConfirmation => _awaitingInviteConfirmation;
  String? _pendingGgGameId;
  int _pendingGgRetries = 0;
  bool _isSendingShot = false;
  String? sessionKey;
  Timer? _shotRetryTimer;
  Timer? _acceptRetryTimer;
  int _shotRetryCount = 0;
  int _acceptRetryCount = 0;
  bool _awaitingInviteConfirmation = false;
  bool _inviteRequiresConfirmation = false;
  String? _selectedOpponentId;
  final Map<int, ({int r, int c, String code})> _enemyShotResults = {};

  bool get canClaimVictoryByBoard {
    var marked = 0;
    for (final row in enemyBoard) {
      for (final cell in row) {
        if (cell == CellState.hit || cell == CellState.sunk) marked++;
      }
    }
    return marked >= totalFleetCells && phase != MatchPhase.finished;
  }

  BattleshipController({
    required this.transport,
    required this.opponentId,
    this.sessionKey,
  }) {
    randomizeFleet();
    _sub = transport.incomingDirectMessages.listen(_onMessage);
  }

  Future<void> handleIncomingMessage(IncomingMeshDm msg) {
    _onMessage(msg);
    return Future.value();
  }

  String _sessionPrefsKey() =>
      'battleship_session_${sessionKey?.isNotEmpty == true ? sessionKey : opponentId}';

  Future<void> restoreSession() async {
    final key = sessionKey;
    if (key == null || key.isEmpty) return;
    final raw = PrefsManager.instance.getString(_sessionPrefsKey());
    if (raw == null || raw.isEmpty) return;
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final savedGameId = data['gameId'] as String?;
      if (savedGameId == null) return;

      gameId = savedGameId;
      opponentId = data['opponentId'] as String? ?? opponentId;
      statusText = data['statusText'] as String? ?? 'Партия восстановлена';
      phase = MatchPhase.values.byName(data['phase'] as String? ?? 'idle');
      _outgoingSeq = data['outgoingSeq'] as int? ?? 0;
      _enemyCommitHash = data['enemyCommitHash'] as String?;
      _lastShotSeq = data['lastShotSeq'] as int?;
      _lastShotRow = data['lastShotRow'] as int?;
      _lastShotCol = data['lastShotCol'] as int?;
      final lastShotAtMs = data['lastShotAtMs'] as int?;
      _lastShotAt = lastShotAtMs == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(lastShotAtMs);
      _awaitingInviteConfirmation =
          data['awaitingInviteConfirmation'] as bool? ?? false;
      _inviteRequiresConfirmation =
          data['inviteRequiresConfirmation'] as bool? ?? false;
      _selectedOpponentId = data['selectedOpponentId'] as String?;

      final myShipsData = data['myShips'] as List<dynamic>? ?? const [];
      myShips = myShipsData.map((rawShip) {
        final ship = rawShip as Map<String, dynamic>;
        final cells = (ship['cells'] as List<dynamic>).map((rawPoint) {
          final point = rawPoint as List<dynamic>;
          return Point<int>(point[0] as int, point[1] as int);
        }).toList();
        final placed = ShipPlacement(ship['id'] as String, cells);
        final hits = (ship['hits'] as List<dynamic>? ?? const []).map((
          rawPoint,
        ) {
          final point = rawPoint as List<dynamic>;
          return Point<int>(point[0] as int, point[1] as int);
        });
        placed.hits.addAll(hits);
        return placed;
      }).toList();

      myBoard = _emptyBoard();
      for (final ship in myShips) {
        for (final point in ship.cells) {
          myBoard[point.x][point.y] = CellState.ship;
        }
      }
      for (final ship in myShips) {
        if (ship.isSunk) {
          for (final point in ship.cells) {
            myBoard[point.x][point.y] = CellState.sunk;
          }
        } else {
          for (final point in ship.hits) {
            myBoard[point.x][point.y] = CellState.hit;
          }
        }
      }

      final myBoardData = data['myBoard'] as List<dynamic>? ?? const [];
      if (myBoardData.length == gridSize) {
        for (var r = 0; r < gridSize; r++) {
          final row = myBoardData[r] as List<dynamic>;
          for (var c = 0; c < gridSize; c++) {
            myBoard[r][c] = CellState.values.byName(row[c] as String);
          }
        }
      }

      final boardData = data['enemyBoard'] as List<dynamic>? ?? const [];
      enemyBoard = _emptyBoard();
      if (boardData.length == gridSize) {
        for (var r = 0; r < gridSize; r++) {
          final row = boardData[r] as List<dynamic>;
          for (var c = 0; c < gridSize; c++) {
            enemyBoard[r][c] = CellState.values.byName(row[c] as String);
          }
        }
      }

      final seen = data['seenEnemySeq'] as List<dynamic>? ?? const [];
      _seenEnemySeq
        ..clear()
        ..addAll(seen.map((value) => value as int));
      final shotResults =
          data['enemyShotResults'] as Map<String, dynamic>? ?? const {};
      _enemyShotResults.clear();
      for (final entry in shotResults.entries) {
        final seq = int.tryParse(entry.key);
        final record = entry.value as Map<String, dynamic>;
        if (seq != null) {
          _enemyShotResults[seq] = (
            r: record['r'] as int,
            c: record['c'] as int,
            code: record['code'] as String,
          );
        }
      }
      if (phase == MatchPhase.waitingAck && _lastShotSeq != null) {
        _startShotRetryTimer();
      }
      if (phase == MatchPhase.waitingAck && _awaitingInviteConfirmation) {
        _startAcceptRetryTimer();
      }
      notifyListeners();
    } catch (_) {
      await clearSession();
    }
  }

  Future<void> clearSession() async {
    if (sessionKey == null || sessionKey!.isEmpty) return;
    await PrefsManager.instance.remove(_sessionPrefsKey());
  }

  Future<void> _saveSession() async {
    if (sessionKey == null ||
        sessionKey!.isEmpty ||
        gameId == null ||
        phase == MatchPhase.finished ||
        phase == MatchPhase.idle) {
      return;
    }
    final data = <String, dynamic>{
      'gameId': gameId,
      'opponentId': opponentId,
      'phase': phase.name,
      'statusText': statusText,
      'outgoingSeq': _outgoingSeq,
      'enemyCommitHash': _enemyCommitHash,
      'lastShotSeq': _lastShotSeq,
      'lastShotRow': _lastShotRow,
      'lastShotCol': _lastShotCol,
      'lastShotAtMs': _lastShotAt?.millisecondsSinceEpoch,
      'awaitingInviteConfirmation': _awaitingInviteConfirmation,
      'inviteRequiresConfirmation': _inviteRequiresConfirmation,
      'selectedOpponentId': _selectedOpponentId,
      'seenEnemySeq': _seenEnemySeq.toList(),
      'enemyShotResults': {
        for (final entry in _enemyShotResults.entries)
          entry.key.toString(): {
            'r': entry.value.r,
            'c': entry.value.c,
            'code': entry.value.code,
          },
      },
      'myBoard': myBoard
          .map((row) => row.map((cell) => cell.name).toList())
          .toList(),
      'myShips': myShips
          .map(
            (ship) => {
              'id': ship.id,
              'cells': ship.cells.map((point) => [point.x, point.y]).toList(),
              'hits': ship.hits.map((point) => [point.x, point.y]).toList(),
            },
          )
          .toList(),
      'enemyBoard': enemyBoard
          .map((row) => row.map((cell) => cell.name).toList())
          .toList(),
    };
    await PrefsManager.instance.setString(_sessionPrefsKey(), jsonEncode(data));
  }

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
    _awaitingInviteConfirmation = false;
    _inviteRequiresConfirmation = true;
    _selectedOpponentId = null;
    phase = MatchPhase.waitingAck;
    statusText = 'Приглашение отправлено по LoRa...';
    notifyListeners();
    unawaited(_saveSession());

    final fullHash = _computeCommitHash();
    final shortHash = fullHash.length > 8 ? fullHash.substring(0, 8) : fullHash;
    await transport.sendDirectMessage(
      peerId: opponentId,
      text: 'MB:I:$gameId:$shortHash:${_encodePeerId(transport.localPeerId)}',
    );
  }

  Future<void> acceptInvite() async {
    if (gameId == null) return;
    enemyBoard = _emptyBoard();
    _outgoingSeq = 0;
    _seenEnemySeq.clear();
    _awaitingInviteConfirmation = _inviteRequiresConfirmation;
    _selectedOpponentId = null;
    phase = _awaitingInviteConfirmation
        ? MatchPhase.waitingAck
        : MatchPhase.enemyTurn;
    statusText = _awaitingInviteConfirmation
        ? 'Согласие отправлено. Ждём подтверждения...'
        : 'Принято. Ждём первый ход соперника...';
    notifyListeners();
    unawaited(_saveSession());

    _pendingGgGameId = null;
    _pendingGgRetries = 0;
    _isSendingShot = false;
    if (_awaitingInviteConfirmation) _startAcceptRetryTimer();
    await _sendInviteAcceptance();
  }

  Future<void> retryInviteAcceptance() async {
    if (!_awaitingInviteConfirmation ||
        phase != MatchPhase.waitingAck ||
        gameId == null) {
      return;
    }
    await _sendInviteAcceptance();
  }

  Future<void> _sendInviteAcceptance() => transport.sendDirectMessage(
    peerId: opponentId,
    text: _inviteRequiresConfirmation
        ? 'MB:A:$gameId:${_encodePeerId(transport.localPeerId)}'
        : 'MB:A:$gameId',
  );

  void _startAcceptRetryTimer() {
    _acceptRetryTimer?.cancel();
    _acceptRetryCount = 0;
    _acceptRetryTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (!_awaitingInviteConfirmation ||
          phase != MatchPhase.waitingAck ||
          _acceptRetryCount >= 10) {
        _stopAcceptRetryTimer();
        return;
      }
      _acceptRetryCount++;
      unawaited(_sendInviteAcceptanceSafely());
    });
  }

  Future<void> _sendInviteAcceptanceSafely() async {
    try {
      await _sendInviteAcceptance();
    } catch (error) {
      debugPrint('Battleship acceptance retry failed: $error');
    }
  }

  void _stopAcceptRetryTimer() {
    _acceptRetryTimer?.cancel();
    _acceptRetryTimer = null;
    _acceptRetryCount = 0;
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
    shotsFired++;
    _shotRetryCount = 0;
    _startShotRetryTimer();
    unawaited(_saveSession());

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
    if (_isSendingShot || phase != MatchPhase.waitingAck || gameId == null) {
      return;
    }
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
      unawaited(_saveSession());
    } finally {
      _isSendingShot = false;
    }
  }

  void _startShotRetryTimer() {
    _shotRetryTimer?.cancel();
    _shotRetryTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (phase != MatchPhase.waitingAck ||
          _isSendingShot ||
          _shotRetryCount >= 10) {
        _shotRetryTimer?.cancel();
        return;
      }
      _shotRetryCount++;
      unawaited(retryLastShot());
    });
  }

  void _stopShotRetryTimer() {
    _shotRetryTimer?.cancel();
    _shotRetryTimer = null;
    _shotRetryCount = 0;
  }

  String? _fallbackOpponentId() {
    if (transport is BattleshipTransport) {
      final ch = (transport as BattleshipTransport).channelId.trim();
      if (ch.isNotEmpty) return ch.startsWith('chan:') ? ch : 'chan:$ch';
    }
    return null;
  }

  void _onMessage(IncomingMeshDm msg) {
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
        phase == MatchPhase.idle ||
        phase == MatchPhase.invited ||
        phase == MatchPhase.finished;

    if (cmd == 'INV' &&
        parts.length >= 5 &&
        _decodePeerId(parts[4]) == transport.localPeerId) {
      return;
    }
    if (cmd == 'INV' &&
        gameId == incomingGameId &&
        msg.senderId == opponentId) {
      return;
    }
    if (cmd == 'INV' && !canAcceptInvite) return;
    if (cmd == 'INV') {
      opponentId = msg.senderId;
    } else if (opponentId.isNotEmpty &&
        msg.senderId != opponentId &&
        cmd != 'GG' &&
        cmd != 'FF') {
      return;
    }

    if (cmd == 'INV' && parts.length >= 4) {
      gameId = incomingGameId;
      _enemyCommitHash = parts[3];
      _inviteRequiresConfirmation =
          parts.length >= 5 && _decodePeerId(parts[4]) != null;
      _selectedOpponentId = null;
      _awaitingInviteConfirmation = false;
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
      unawaited(_saveSession());
      notifyListeners();
      return;
    }

    if (incomingGameId != gameId && cmd != 'GG' && cmd != 'FF') return;

    if (cmd == 'ACC') {
      final accepterId = parts.length >= 4 ? _decodePeerId(parts[3]) : null;
      if (_awaitingInviteConfirmation && accepterId == transport.localPeerId) {
        return;
      }
      if (phase == MatchPhase.waitingAck && !_awaitingInviteConfirmation) {
        opponentId = msg.senderId;
        _selectedOpponentId = accepterId ?? msg.senderId;
        phase = MatchPhase.myTurn;
        statusText = 'Соперник готов. Ваш ход!';
        unawaited(_saveSession());
        notifyListeners();
        if (_inviteRequiresConfirmation) {
          unawaited(_sendInviteConfirmationSafely());
        }
      } else if (phase == MatchPhase.myTurn &&
          _selectedOpponentId != null &&
          _inviteRequiresConfirmation) {
        unawaited(_sendInviteConfirmationSafely());
      }
    } else if (cmd == 'C' && parts.length >= 4) {
      if (phase == MatchPhase.waitingAck && _awaitingInviteConfirmation) {
        final acceptedPeerId = _decodePeerId(parts[3]);
        _stopAcceptRetryTimer();
        _awaitingInviteConfirmation = false;
        if (acceptedPeerId == transport.localPeerId) {
          phase = MatchPhase.enemyTurn;
          statusText = 'Вызов принят. Ждём первый ход соперника...';
        } else {
          phase = MatchPhase.finished;
          statusText = 'Вызов принят другим игроком';
        }
        unawaited(_saveSession());
        if (phase == MatchPhase.finished) unawaited(clearSession());
        notifyListeners();
      } else if (phase == MatchPhase.invited) {
        phase = MatchPhase.finished;
        statusText = 'Вызов принят другим игроком';
        unawaited(clearSession());
        notifyListeners();
      }
    } else if (cmd == 'SHOT' && parts.length >= 5) {
      if (phase == MatchPhase.finished) return;
      final seq = int.tryParse(parts[3]);
      if (seq == null || seq < 0) return;
      int r;
      int c;
      if (parts[4].contains(',')) {
        final coords = parts[4].split(',');
        if (coords.length != 2) return;
        final parsedRow = int.tryParse(coords[0]);
        final parsedCol = int.tryParse(coords[1]);
        if (parsedRow == null || parsedCol == null) return;
        r = parsedRow;
        c = parsedCol;
      } else {
        final idx = int.tryParse(parts[4]);
        if (idx == null || idx < 0 || idx >= gridSize * gridSize) return;
        r = idx ~/ gridSize;
        c = idx % gridSize;
      }
      if (r < 0 || r >= gridSize || c < 0 || c >= gridSize) return;

      if (_seenEnemySeq.contains(seq)) {
        final stored = _enemyShotResults[seq];
        if (stored != null) {
          unawaited(
            _sendShotResult(
              seq,
              stored.r,
              stored.c,
              stored.code,
              gameOver:
                  phase == MatchPhase.finished &&
                  myShips.every((s) => s.isSunk),
            ),
          );
        }
        return;
      }
      if (phase != MatchPhase.enemyTurn) return;
      _seenEnemySeq.add(seq);

      final res = _applyIncomingShot(r, c);
      final code = switch (res) {
        ShotResult.miss => 'M',
        ShotResult.hit => 'H',
        ShotResult.sunk => 'S',
      };
      _enemyShotResults[seq] = (r: r, c: c, code: code);
      shotsReceived++;

      final gameOver = myShips.every((s) => s.isSunk);
      if (gameOver) {
        _pendingGgGameId = gameId;
        _pendingGgRetries = 1;
        phase = MatchPhase.finished;
        statusText = 'Поражение: весь флот потерян';
      } else if (res == ShotResult.miss) {
        phase = MatchPhase.myTurn;
        statusText = 'Соперник промахнулся. Ваш ход!';
      } else {
        phase = MatchPhase.enemyTurn;
        statusText = res == ShotResult.sunk
            ? 'Ваш корабль потоплен. Ход соперника...'
            : 'Ваш корабль подбит. Ход соперника...';
      }
      notifyListeners();
      unawaited(_saveSession());
      unawaited(_sendShotResult(seq, r, c, code, gameOver: gameOver));
    } else if (cmd == 'RES' && parts.length >= 6) {
      final seq = int.tryParse(parts[3]);
      if (seq == null || seq != _lastShotSeq) {
        return;
      }

      int r;
      int c;
      if (parts[4].contains(',')) {
        final coords = parts[4].split(',');
        if (coords.length != 2) return;
        final parsedRow = int.tryParse(coords[0]);
        final parsedCol = int.tryParse(coords[1]);
        if (parsedRow == null || parsedCol == null) return;
        r = parsedRow;
        c = parsedCol;
      } else {
        final idx = int.tryParse(parts[4]);
        if (idx == null || idx < 0 || idx >= gridSize * gridSize) return;
        r = idx ~/ gridSize;
        c = idx % gridSize;
      }
      final code = parts[5];
      if (r < 0 ||
          r >= gridSize ||
          c < 0 ||
          c >= gridSize ||
          r != _lastShotRow ||
          c != _lastShotCol ||
          (code != 'M' && code != 'H' && code != 'S')) {
        return;
      }

      _lastShotSeq = null;
      _lastShotRow = null;
      _lastShotCol = null;
      _lastShotAt = null;
      _isSendingShot = false;
      _stopShotRetryTimer();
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
        statusText = code == 'S'
            ? 'Потопил! Стреляйте ещё'
            : 'Попадание! Стреляйте ещё';
      }
      unawaited(_saveSession());
      if (phase == MatchPhase.finished) {
        unawaited(clearSession());
      }
      notifyListeners();
    } else if (cmd == 'GG') {
      if (phase == MatchPhase.idle) return;
      _lastShotSeq = null;
      _lastShotRow = null;
      _lastShotCol = null;
      _lastShotAt = null;
      _isSendingShot = false;
      _stopShotRetryTimer();
      phase = MatchPhase.finished;
      statusText = 'Победа! (hash соперника: ${_enemyCommitHash ?? "-"})';
      unawaited(clearSession());
      notifyListeners();
    } else if (cmd == 'FF') {
      _lastShotSeq = null;
      _lastShotRow = null;
      _lastShotCol = null;
      _lastShotAt = null;
      _isSendingShot = false;
      _stopShotRetryTimer();
      phase = MatchPhase.finished;
      statusText = 'Победа: соперник сдался';
      unawaited(clearSession());
      notifyListeners();
    }
  }

  Future<void> _sendShotResult(
    int seq,
    int row,
    int col,
    String code, {
    required bool gameOver,
  }) async {
    final idx = row * gridSize + col;
    try {
      await transport.sendDirectMessage(
        peerId: opponentId,
        text: 'MB:R:$gameId:$seq:$idx:$code',
      );
      if (gameOver) {
        await transport.sendDirectMessage(
          peerId: opponentId,
          text: 'MB:G:$gameId',
        );
      }
    } catch (error) {
      debugPrint('Battleship response send failed: $error');
    }
  }

  Future<void> _sendInviteConfirmationSafely() async {
    final selectedOpponentId = _selectedOpponentId;
    if (selectedOpponentId == null || gameId == null) return;
    try {
      await transport.sendDirectMessage(
        peerId: opponentId,
        text: 'MB:C:$gameId:${_encodePeerId(selectedOpponentId)}',
      );
    } catch (error) {
      debugPrint('Battleship invite confirmation failed: $error');
    }
  }

  String _encodePeerId(String peerId) =>
      base64Url.encode(utf8.encode(peerId)).replaceAll('=', '');

  String? _decodePeerId(String encoded) {
    try {
      final normalized = base64Url.normalize(encoded);
      return utf8.decode(base64Url.decode(normalized));
    } on FormatException {
      return null;
    }
  }

  Future<void> forfeitGame() async {
    final currentGameId = gameId;
    _lastShotSeq = null;
    _lastShotRow = null;
    _lastShotCol = null;
    _lastShotAt = null;

    if (currentGameId != null &&
        phase != MatchPhase.idle &&
        phase != MatchPhase.finished) {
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
    _stopShotRetryTimer();
    _stopAcceptRetryTimer();
    await clearSession();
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
    _stopShotRetryTimer();
    _stopAcceptRetryTimer();
    _sub?.cancel();
    super.dispose();
  }
}
