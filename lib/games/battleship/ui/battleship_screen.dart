import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../battleship_game.dart';

/// Простой контроллер звуковых эффектов без внешних ассетов и правок pubspec.yaml.
/// Использует платформенный канал `meshcore_open/battleship_sfx` (если подключён нативный
/// Android SoundPool/ToneGenerator) с безопасным фолбэком на SystemSound + HapticFeedback.
class BattleshipSoundController {
  bool soundEnabled;
  bool vibrationEnabled;
  static const MethodChannel _channel =
      MethodChannel('meshcore_open/battleship_sfx');

  BattleshipSoundController({
    this.soundEnabled = true,
    this.vibrationEnabled = true,
  });

  Future<void> _vibrate(Future<void> Function() action) async {
    if (!vibrationEnabled) return;
    try {
      await action();
    } catch (_) {}
  }

  Future<void> _play(String cue, SystemSoundType fallbackSound) async {
    if (!soundEnabled) return;
    try {
      await _channel.invokeMethod<void>('play', {'cue': cue});
      return;
    } catch (_) {
      // Фолбэк, если нативный обработчик не зарегистрирован.
    }
    await SystemSound.play(fallbackSound);
  }

  Future<void> playShot() async {
    await _vibrate(HapticFeedback.lightImpact);
    await _play('shot', SystemSoundType.click);
  }

  Future<void> playHit({bool sunk = false}) async {
    if (sunk) {
      await _vibrate(HapticFeedback.heavyImpact);
      await _play('sunk', SystemSoundType.alert);
    } else {
      await _vibrate(HapticFeedback.mediumImpact);
      await _play('hit', SystemSoundType.alert);
    }
  }

  Future<void> playMiss() async {
    await _vibrate(HapticFeedback.selectionClick);
    await _play('miss', SystemSoundType.click);
  }

  Future<void> playVictory() async {
    await _vibrate(HapticFeedback.heavyImpact);
    await _play('victory', SystemSoundType.alert);
  }

  Future<void> playDefeat() async {
    await _vibrate(HapticFeedback.heavyImpact);
    await _play('defeat', SystemSoundType.click);
  }
}

class BattleshipScreen extends StatefulWidget {
  final BattleshipController controller;

  const BattleshipScreen({super.key, required this.controller});

  @override
  State<BattleshipScreen> createState() => _BattleshipScreenState();
}

class _BattleshipScreenState extends State<BattleshipScreen> {
  final BattleshipSoundController _sound = BattleshipSoundController(
    soundEnabled: true,
    vibrationEnabled: true,
  );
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
        } else if (c.statusText.startsWith('Поражение') || c.statusText.startsWith('Вы вышли')) {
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

  Future<void> _confirmForfeitAndExit() async {
    final c = widget.controller;
    final inActiveMatch =
        c.phase != MatchPhase.idle && c.phase != MatchPhase.finished;
    if (!inActiveMatch) {
      if (mounted) Navigator.of(context).pop();
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Выйти из игры?'),
        content: const Text(
          'Партия будет завершена досрочно, сопернику отправится сигнал выхода.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Сдаться и выйти'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    await c.forfeitGame();
    if (mounted) Navigator.of(context).pop();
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
                setState(() => _sound.soundEnabled = !_sound.soundEnabled);
              } else if (value == 'toggle_vibration') {
                setState(
                  () => _sound.vibrationEnabled = !_sound.vibrationEnabled,
                );
              } else if (value == 'forfeit_exit') {
                unawaited(_confirmForfeitAndExit());
              }
            },
            itemBuilder: (context) => [
              CheckedPopupMenuItem(
                value: 'toggle_sound',
                checked: _sound.soundEnabled,
                child: const Text('Звуковые эффекты'),
              ),
              CheckedPopupMenuItem(
                value: 'toggle_vibration',
                checked: _sound.vibrationEnabled,
                child: const Text('Вибрация'),
              ),
              const PopupMenuDivider(),
              const PopupMenuItem(
                value: 'forfeit_exit',
                child: Text('Сдаться и выйти'),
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
              SizedBox(
                height: 76,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      c.statusText,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (c.phase == MatchPhase.idle || c.phase == MatchPhase.finished)
                      SizedBox(
                        height: 34,
                        child: FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: Colors.redAccent,
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: () => unawaited(c.inviteOpponent()),
                          child: const Text('Вызвать на бой'),
                        ),
                      )
                    else if (c.phase == MatchPhase.invited)
                      SizedBox(
                        height: 34,
                        child: FilledButton(
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: () => unawaited(c.acceptInvite()),
                          child: const Text('Принять вызов'),
                        ),
                      )
                    else if (showRetry)
                      SizedBox(
                        height: 34,
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: () => unawaited(c.retryLastShot()),
                          icon: const Icon(Icons.refresh, size: 16),
                          label: Text(
                            waitedSeconds >= 10
                                ? 'Повторить (${waitedSeconds}с)'
                                : 'Повторить выстрел',
                          ),
                        ),
                      ),
                  ],
                ),
              ),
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
              '☠️',
              style: TextStyle(fontSize: 13, height: 1.0),
            ),
          );
        } else if (state == CellState.sunk) {
          bg = const Color(0xFFD32F2F);
          child = const Center(
            child: Text(
              '☠️',
              style: TextStyle(fontSize: 15, height: 1.0),
            ),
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

