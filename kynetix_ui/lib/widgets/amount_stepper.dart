import 'package:flutter/material.dart';

import '../config/app_theme.dart';

// ─── Amount, one tap at a time ────────────────────────────────────────────────
// "2 roti" to "3 roti" without a keyboard. Steps suit the unit: whole pieces,
// half katoris, grams in tens that widen as the amount grows, always landing
// on round numbers.

const _weights = {'g', 'gm', 'gms', 'gram', 'grams', 'ml', 'milliliter', 'milliliters', 'millilitre', 'millilitres'};
const _measures = {
  'katori', 'katoris', 'bowl', 'bowls', 'cup', 'cups', 'glass', 'glasses', 'plate', 'plates', 'ladle', 'ladles', //
  'scoop', 'scoops', 'tsp', 'tbsp', 'teaspoon', 'teaspoons', 'tablespoon', 'tablespoons', 'spoon', 'spoons', 'l', 'kg',
};

/// The amount one tap up or down from [quantity], or null when a step down
/// would leave nothing.
double? nextAmount(String unit, double quantity, {required bool up}) {
  final u = unit.trim().toLowerCase();
  final double step;
  if (_weights.contains(u)) {
    // The step below a boundary belongs to the smaller amount: 100 goes to 90.
    final at = up ? quantity : quantity - 0.001;
    step = at < 100 ? 10 : (at < 300 ? 25 : 50);
  } else if (_measures.contains(u)) {
    step = 0.5;
  } else {
    step = (up ? quantity < 1 : quantity <= 1) ? 0.5 : 1;
  }
  final turns = quantity / step;
  final next = up ? ((turns + 1e-6).floor() + 1) * step : ((turns - 1e-6).ceil() - 1) * step;
  return next < 1e-6 ? null : next;
}

/// Minus and plus in one pill. At the smallest amount minus becomes a bin.
class AmountStepper extends StatelessWidget {
  const AmountStepper({
    super.key,
    required this.unit,
    required this.quantity,
    required this.name,
    required this.onChanged,
    required this.onRemove,
  });

  final String unit, name;
  final double quantity;
  final ValueChanged<double> onChanged;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final less = nextAmount(unit, quantity, up: false);
    return Container(
      decoration: BoxDecoration(
        gradient: KShade.sunken(KColor.card),
        borderRadius: KRadius.pill,
        border: Border.all(color: KColor.hairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _StepButton(
            icon: less == null ? Icons.delete_outline_rounded : Icons.remove_rounded,
            label: less == null ? 'Remove $name' : 'Less $name',
            onTap: less == null ? onRemove : () => onChanged(less),
          ),
          Container(width: 1, height: 18, color: KColor.hairline),
          _StepButton(
            icon: Icons.add_rounded,
            label: 'More $name',
            onTap: () => onChanged(nextAmount(unit, quantity, up: true)!),
          ),
        ],
      ),
    );
  }
}

class _StepButton extends StatelessWidget {
  const _StepButton({required this.icon, required this.label, required this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Pressable(
        onTap: onTap,
        scale: 0.88,
        borderRadius: KRadius.pill,
        semanticLabel: label,
        child: SizedBox(
          width: 48,
          height: 48,
          child: AnimatedSwitcher(
            duration: KMotion.of(context, KMotion.quick),
            child: Icon(icon, key: ValueKey(icon), size: 20, color: KColor.textPrimary),
          ),
        ),
      );
}
