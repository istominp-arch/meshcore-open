import 'package:flutter/material.dart';
import '../battleship_game.dart';

class BattleshipScreen extends StatefulWidget {
  final BattleshipController controller;
  const BattleshipScreen({super.key, required this.controller});

  @override
  State<BattleshipScreen> createState() => _BattleshipScreenState();
}

class _BattleshipScreenState extends State<BattleshipScreen> {
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onUpdate);
  }

  void _onUpdate() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onUpdate);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Морской бой (LoRa)'),
        actions: [
          IconButton(
            icon: const Icon(Icons.shuffle),
            tooltip: 'Переставить флот',
            onPressed: c.phase == MatchPhase.idle || c.phase == MatchPhase.finished
                ? c.randomizeFleet
                : null,
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          children: [
            Text(c.statusText, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                if (c.phase == MatchPhase.idle || c.phase == MatchPhase.finished)
                  FilledButton(
                    onPressed: c.inviteOpponent,
                    child: const Text('Вызвать на бой'),
                  ),
                if (c.phase == MatchPhase.invited)
                  FilledButton(
                    onPressed: c.acceptInvite,
                    child: const Text('Принять вызов'),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            const Text('Поле противника (нажмите для выстрела)'),
            Expanded(child: _GridView(board: c.enemyBoard, hideShips: true, onTap: c.fireAt)),
            const SizedBox(height: 8),
            const Text('Ваш флот'),
            SizedBox(height: 180, child: _GridView(board: c.myBoard, hideShips: false)),
          ],
        ),
      ),
    );
  }
}

class _GridView extends StatelessWidget {
  final List<List<CellState>> board;
  final bool hideShips;
  final Future<void> Function(int r, int c)? onTap;

  const _GridView({required this.board, required this.hideShips, this.onTap});

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: BattleshipController.gridSize,
        crossAxisSpacing: 2,
        mainAxisSpacing: 2,
      ),
      itemCount: 100,
      itemBuilder: (_, idx) {
        final r = idx ~/ 10;
        final c = idx % 10;
        final state = board[r][c];
        Color color = Colors.blueGrey.shade100;
        String label = '';
        if (!hideShips && state == CellState.ship) color = Colors.blue.shade600;
        if (state == CellState.miss) {
          color = Colors.grey.shade300;
          label = '•';
        } else if (state == CellState.hit) {
          color = Colors.orange.shade600;
          label = '✕';
        } else if (state == CellState.sunk) {
          color = Colors.red.shade700;
          label = '☠';
        }
        return InkWell(
          onTap: onTap == null ? null : () => onTap!(r, c),
          child: Container(
            alignment: Alignment.center,
            color: color,
            child: Text(label, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          ),
        );
      },
    );
  }
}
