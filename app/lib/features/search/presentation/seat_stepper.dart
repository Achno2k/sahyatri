import 'package:flutter/material.dart';

import '../../../core/theme.dart';

/// "− 2 seats +" control, 1..[max].
class SeatStepper extends StatelessWidget {
  const SeatStepper({super.key, required this.value, required this.max, required this.onChanged, this.bare = false});

  /// Round outlined buttons and no box, for steppers that sit inside a card.
  final bool bare;

  final int value;
  final int max;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    if (bare) {
      final round = IconButton.styleFrom(side: const BorderSide(color: AppColors.line), foregroundColor: AppColors.ink);
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton.outlined(
            tooltip: 'Fewer seats',
            style: round,
            onPressed: value > 1 ? () => onChanged(value - 1) : null,
            icon: const Icon(Icons.remove, size: 18),
          ),
          SizedBox(width: 36, child: Text('$value', textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium)),
          IconButton.outlined(
            tooltip: 'More seats',
            style: round,
            onPressed: value < max ? () => onChanged(value + 1) : null,
            icon: const Icon(Icons.add, size: 18),
          ),
        ],
      );
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppColors.card,
        border: Border.all(color: AppColors.line),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: 'Fewer seats',
            onPressed: value > 1 ? () => onChanged(value - 1) : null,
            icon: const Icon(Icons.remove),
          ),
          Text('$value ${value == 1 ? 'seat' : 'seats'}', style: Theme.of(context).textTheme.titleSmall),
          IconButton(
            tooltip: 'More seats',
            onPressed: value < max ? () => onChanged(value + 1) : null,
            icon: const Icon(Icons.add),
          ),
        ],
      ),
    );
  }
}
