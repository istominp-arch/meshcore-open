import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../battleship_game.dart';

class BattleshipSoundController {
  bool enabled;

  BattleshipSoundController({this.enabled = true});

  Future<void> playShot() async {
    if (!enabled) return;
    HapticFeedback.lightImpact();
    await SystemSound.play(SystemSoundType.click);
  }

  Future<void> playHit({bool sunk = false}) async {
    if (!enabled) return;
    if (sunk) {
      HapticFeedback.heavyImpact();
    } else {
      HapticFeedback.mediumImpact();
    }
    await SystemSound.play(SystemSoundType.alert);
  }

  Future<void> playMiss() async {
    if (!enabled) return;
    HapticFeedback.selectionClick();
    await SystemSound.play(SystemSoundType.click);
  }

  Future<void> playVictory() async {
    if (!enabled) return;
    HapticFeedback.heavyImpact();
    await SystemSound.play(SystemSoundType.alert);
  }

  Future<void> playDefeat() async {
    if (!enabled) return;
    HapticFeedback.heavyImpact();
    await SystemSound.play(SystemSoundType.click);
  }
}

class BattleshipScreen extends StatefulWidget {
  final BattleshipController controller;

  const BattleshipScreen({super.key, required this.controller});

  @override
  State<BattleshipScreen> createState() => _BattleshipScreenState();
}

class _BattleshipScreenState extends State<BattleshipScreen> {
  final BattleshipSoundController _sound = BattleshipSoundController(enabled: true);
  MatchPhase? _lastPhase;
  String _lastStatus = '';
  Timer? _retryHintTimer;

  // Контрастная точка промаха (тёмно-синяя; при желании можно заменить на Colors.redAccent).
  static const Color _missDotColor = Color(0xFF0D47A1);

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    _retryHintTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (!mounted) return;
      if (widget.controller.phase == MatchPhase.waitingAck) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _retryHintTimer?.cancel();
    widget.controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final c = widget.controller;
    if (c.phase != _lastPhase || c.statusText != _lastStatus) {
      if (c.phase == MatchPhase.finished) {
        if (c.statusText.startsWith('Победа')) {
          unawaited(_sound.playVictory());
        } else if (c.statusText.startsWith('Поражение')) {
          unawaited(_sound.playDefeat());
        }
      } else if (c.statusText.contains('Потопил')) {
        unawaited(_sound.playHit(sunk: true));
      } else if (c.statusText.contains('Попадание')) {
        unawaited(_sound.playHit(sunk: false));
      } else if (c.statusText.startsWith('Мимо')) {
        unawaited(_sound.playMiss());
      }
      _lastPhase = c.phase;
      _lastStatus = c.statusText;
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final showRetry =
        c.phase == MatchPhase.waitingAck && c.lastShotSeq != null;
    final waitedSeconds = c.lastShotAt == null
        ? 0
        : DateTime.now().difference(c.lastShotAt!).inSeconds;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Морской бой (LoRa)'),
        actions: [
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert),
            onSelected: (value) {
              if (value == 'toggle_sound') {
                setState(() => _sound.enabled = !_sound.enabled);
              }
            },
            itemBuilder: (context) => [
              CheckedPopupMenuItem(
                value: 'toggle_sound',
                checked: _sound.enabled,
                child: const Text('Звуковые эффекты'),
              ),
            ],
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Column(
            children: [
              Text(
                c.statusText,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 6),
              if (c.phase == MatchPhase.idle || c.phase == MatchPhase.finished)
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
                  onPressed: () => unawaited(c.inviteOpponent()),
                  child: const Text('Вызвать на бой'),
                ),
              if (c.phase == MatchPhase.invited)
                FilledButton(
                  onPressed: () => unawaited(c.acceptInvite()),
                  child: const Text('Принять вызов'),
                ),
              if (showRetry) ...[
                const SizedBox(height: 4),
                OutlinedButton.icon(
                  onPressed: () => unawaited(c.retryLastShot()),
                  icon: const Icon(Icons.refresh, size: 18),
                  label: Text(
                    waitedSeconds >= 10
                        ? 'Повторить выстрел (${waitedSeconds}с)'
                        : 'Повторить выстрел',
                  ),
                ),
              ],
              const SizedBox(height: 6),
              Expanded(
                flex: 6,
                child: Column(
                  children: [
                    const Text(
                      'Поле противника (нажмите для выстрела)',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 4),
                    Expanded(
                      child: Center(
                        child: AspectRatio(
                          aspectRatio: 1,
                          child: _BoardGrid(
                            board: c.enemyBoard,
                            showShips: false,
                            onCellTap: (r, cIdx) async {
                              if (c.phase != MatchPhase.myTurn) return;
                              await _sound.playShot();
                              await c.fireAt(r, cIdx);
                            },
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Expanded(
                flex: 4,
                child: Column(
                  children: [
                    const Text(
                      'Ваш флот',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 4),
                    Expanded(
                      child: Center(
                        child: AspectRatio(
                          aspectRatio: 1,
                          child: _BoardGrid(
                            board: c.myBoard,
                            showShips: true,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BoardGrid extends StatelessWidget {
  final List<List<CellState>> board;
  final bool showShips;
  final Future<void> Function(int r, int c)? onCellTap;

  const _BoardGrid({
    required this.board,
    required this.showShips,
    this.onCellTap,
  });

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: BattleshipController.gridSize,
        crossAxisSpacing: 2,
        mainAxisSpacing: 2,
      ),
      itemCount: BattleshipController.gridSize * BattleshipController.gridSize,
      itemBuilder: (context, index) {
        final r = index ~/ BattleshipController.gridSize;
        final c = index % BattleshipController.gridSize;
        final state = board[r][c];

        Color bg = const Color(0xFFCFD8DC);
        Widget? child;

        if (state == CellState.ship && showShips) {
          bg = const Color(0xFF1E88E5);
        } else if (state == CellState.miss) {
          child = const Center(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: _BattleshipScreenState._missDotColor,
                shape: BoxShape.circle,
              ),
              child: SizedBox(width: 8, height: 8),
            ),
          );
        } else if (state == CellState.hit) {
          bg = const Color(0xFFFB8C00);
          child = const Center(
            child: Text(
              '×',
              style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
            ),
          );
        } else if (state == CellState.sunk) {
          bg = const Color(0xFFD32F2F);
          child = const Center(
            child: Icon(Icons.close, size: 14, color: Colors.white),
          );
        }

        return InkWell(
          onTap: onCellTap == null ? null : () => unawaited(onCellTap!(r, c)),
          child: Container(
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(2),
            ),
            child: child,
          ),
        );
      },
    );
  }
}

