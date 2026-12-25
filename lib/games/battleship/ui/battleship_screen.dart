import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../l10n/l10n.dart';
import '../battleship_game.dart';

/// Простой контроллер звуковых эффектов без внешних ассетов и правок pubspec.yaml.
/// Использует платформенный канал `meshcore_open/battleship_sfx` (если подключён нативный
/// Android SoundPool/ToneGenerator) с безопасным фолбэком на SystemSound + HapticFeedback.
class BattleshipSoundController {
  bool soundEnabled;
  bool vibrationEnabled;
  static const MethodChannel _channel = MethodChannel(
    'meshcore_open/battleship_sfx',
  );

  BattleshipSoundController({
    this.soundEnabled = true,
    this.vibrationEnabled = true,
  });

  Future<void> _vibrate(Future<void> Function() action) async {
    if (!vibrationEnabled) return;
    try {
      await action();
    } catch (_) {
      try {
        await HapticFeedback.vibrate();
      } catch (_) {}
    }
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
  int _lastShotsFired = 0;
  int _lastShotsReceived = 0;

  // Контрастная точка промаха (тёмно-синяя; при желании можно заменить на Colors.redAccent).
  static const Color _missDotColor = Color(0xFF0D47A1);

  @override
  void initState() {
    super.initState();
    _lastShotsFired = widget.controller.shotsFired;
    _lastShotsReceived = widget.controller.shotsReceived;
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
    if (c.shotsFired > _lastShotsFired ||
        c.shotsReceived > _lastShotsReceived) {
      unawaited(_sound.playShot());
    }
    _lastShotsFired = c.shotsFired;
    _lastShotsReceived = c.shotsReceived;
    if (c.phase != _lastPhase || c.statusText != _lastStatus) {
      if (c.phase == MatchPhase.finished) {
        if (c.statusText.startsWith('Победа')) {
          unawaited(_sound.playVictory());
        } else if (c.statusText.startsWith('Поражение') ||
            c.statusText.startsWith('Вы вышли')) {
          unawaited(_sound.playDefeat());
        }
      } else if (c.statusText.contains('Ваш корабль потоплен')) {
        unawaited(_sound.playHit(sunk: true));
      } else if (c.statusText.contains('Ваш корабль подбит')) {
        unawaited(_sound.playHit());
      } else if (c.statusText.startsWith('Соперник промахнулся')) {
        unawaited(_sound.playMiss());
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

  void _pauseAndExit() {
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final showRetry = c.phase == MatchPhase.waitingAck && c.lastShotSeq != null;
    final showAcceptRetry =
        c.phase == MatchPhase.waitingAck && c.awaitingInviteConfirmation;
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
                final next = !_sound.soundEnabled;
                setState(() => _sound.soundEnabled = next);
                if (next) unawaited(_sound.playShot());
              } else if (value == 'toggle_vibration') {
                final next = !_sound.vibrationEnabled;
                setState(() => _sound.vibrationEnabled = next);
                if (next) {
                  unawaited(_sound._vibrate(HapticFeedback.mediumImpact));
                }
              } else if (value == 'forfeit_exit') {
                unawaited(_confirmForfeitAndExit());
              } else if (value == 'pause_exit') {
                _pauseAndExit();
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
                value: 'pause_exit',
                child: Text('Свернуть (не сдаться)'),
              ),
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
                      style: Theme.of(context).textTheme.bodyMedium
                          ?.copyWith(fontWeight: FontWeight.w600),
                    ),
                    if (c.phase == MatchPhase.idle ||
                        c.phase == MatchPhase.finished)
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
                                ? 'Повторить ($waitedSecondsс)'
                                : 'Повторить выстрел',
                          ),
                        ),
                      )
                    else if (showAcceptRetry)
                      SizedBox(
                        height: 34,
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: () => unawaited(c.retryInviteAcceptance()),
                          icon: const Icon(Icons.refresh, size: 16),
                          label: Text(context.l10n.common_retry),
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
                          child: _BoardGrid(board: c.myBoard, showShips: true),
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
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF263238), Color(0xFF102027)],
        ),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: const Color(0xFF546E7A), width: 1.2),
        boxShadow: const [
          BoxShadow(
            color: Color(0x66000000),
            offset: Offset(0, 4),
            blurRadius: 10,
          ),
        ],
      ),
      child: GridView.builder(
        physics: const NeverScrollableScrollPhysics(),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: BattleshipController.gridSize,
          crossAxisSpacing: 2.5,
          mainAxisSpacing: 2.5,
        ),
        itemCount:
            BattleshipController.gridSize * BattleshipController.gridSize,
        itemBuilder: (context, index) {
          final r = index ~/ BattleshipController.gridSize;
          final c = index % BattleshipController.gridSize;
          final state = board[r][c];

          List<Color> cellGradient = const [
            Color(0xFFECEFF1),
            Color(0xFFB0BEC5),
          ];
          Color borderColor = const Color(0xFF90A4AE);
          List<BoxShadow> shadows = const [
            BoxShadow(
              color: Color(0x33000000),
              offset: Offset(0, 1.5),
              blurRadius: 1.5,
            ),
          ];
          Widget? child;

          if (state == CellState.ship && showShips) {
            cellGradient = const [Color(0xFF42A5F5), Color(0xFF1565C0)];
            borderColor = const Color(0xFF90CAF9);
            shadows = const [
              BoxShadow(
                color: Color(0x550D47A1),
                offset: Offset(0, 2),
                blurRadius: 2.5,
              ),
            ];
          } else if (state == CellState.miss) {
            cellGradient = const [Color(0xFFE3F2FD), Color(0xFFBBDEFB)];
            child = const Center(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: _BattleshipScreenState._missDotColor,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: Color(0x55000000),
                      offset: Offset(0, 1),
                      blurRadius: 1.5,
                    ),
                  ],
                ),
                child: SizedBox(width: 8, height: 8),
              ),
            );
          } else if (state == CellState.hit) {
            // Одиночное попадание: пламя поверх янтарного свечения.
            cellGradient = const [Color(0xFFFFB74D), Color(0xFFEF6C00)];
            borderColor = const Color(0xFFFFE0B2);
            child = const Center(
              child: Text(
                '🔥',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.0,
                  shadows: [
                    Shadow(
                      color: Color(0x88000000),
                      offset: Offset(0, 1),
                      blurRadius: 2,
                    ),
                  ],
                ),
              ),
            );
          } else if (state == CellState.sunk) {
            // Полностью потопленный корабль: череп с костями.
            cellGradient = const [Color(0xFFE53935), Color(0xFF8E0000)];
            borderColor = const Color(0xFFFF8A80);
            shadows = const [
              BoxShadow(
                color: Color(0x664A0000),
                offset: Offset(0, 2),
                blurRadius: 3,
              ),
            ];
            child = const Center(
              child: Text(
                '☠️',
                style: TextStyle(
                  fontSize: 15,
                  height: 1.0,
                  shadows: [
                    Shadow(
                      color: Color(0x99000000),
                      offset: Offset(0, 1),
                      blurRadius: 2,
                    ),
                  ],
                ),
              ),
            );
          }

          return InkWell(
            onTap: onCellTap == null ? null : () => unawaited(onCellTap!(r, c)),
            borderRadius: BorderRadius.circular(3),
            child: Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: cellGradient,
                ),
                borderRadius: BorderRadius.circular(3),
                border: Border.all(color: borderColor, width: 0.7),
                boxShadow: shadows,
              ),
              child: child,
            ),
          );
        },
      ),
    );
  }
}
