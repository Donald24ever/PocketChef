import 'package:flutter/material.dart';

import '../../../core/theme/theme_extensions.dart';
import '../../../core/utils/haptics.dart';

/// One row of an ingredient checklist.
///
/// Ticking it pops a Material 3 checkmark, draws a line through the text with
/// a smooth left-to-right animation and dims the label — no instant state
/// changes, everything eases into place.
class CheckableIngredientTile extends StatelessWidget {
  const CheckableIngredientTile({
    super.key,
    required this.label,
    required this.checked,
    required this.onToggle,
    this.quantity,
    this.trailing,
    this.dense = false,
  });

  final String label;
  final bool checked;
  final VoidCallback onToggle;

  /// Optional scaled quantity shown to the left of the label (``2 medium``).
  final String? quantity;

  /// Optional trailing widget (an "add to cart" action, a hint, …).
  final Widget? trailing;

  /// Tighter vertical rhythm for long lists inside cooking mode.
  final bool dense;

  static const _strikeDuration = Duration(milliseconds: 320);

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    final textStyle = context.ui(dense ? 15 : 15.5, height: 1.3);

    return Semantics(
      checked: checked,
      button: true,
      label: quantity == null ? label : '$quantity $label',
      child: InkWell(
        onTap: () {
          Haptics.light();
          onToggle();
        },
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: EdgeInsets.symmetric(
            vertical: dense ? 5 : 7,
            horizontal: 4,
          ),
          child: Row(
            children: [
              _AnimatedCheck(checked: checked),
              const SizedBox(width: 12),
              if (quantity != null) ...[
                SizedBox(
                  width: 84,
                  child: Text(
                    quantity!,
                    style: context.ui(
                      14,
                      weight: FontWeight.w700,
                      color: checked ? c.inkTertiary : c.olive,
                    ),
                  ),
                ),
              ],
              Expanded(
                child: _StrikethroughLabel(
                  label: label,
                  checked: checked,
                  style: textStyle,
                  strikeColor: c.inkSecondary,
                ),
              ),
              ?trailing,
            ],
          ),
        ),
      ),
    );
  }
}

class _AnimatedCheck extends StatelessWidget {
  const _AnimatedCheck({required this.checked});

  final bool checked;

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
      width: 26,
      height: 26,
      decoration: BoxDecoration(
        color: checked ? c.olive : Colors.transparent,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(
          color: checked ? c.olive : c.inkTertiary.withValues(alpha: 0.55),
          width: 1.7,
        ),
      ),
      child: Center(
        child: AnimatedScale(
          scale: checked ? 1 : 0.2,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutBack,
          child: AnimatedOpacity(
            opacity: checked ? 1 : 0,
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            child: Icon(
              Icons.check_rounded,
              size: 17,
              color: checked ? c.background : Colors.transparent,
            ),
          ),
        ),
      ),
    );
  }
}

/// Label whose strike-through line sweeps across the *rendered* text and stops
/// exactly at the last character.
///
/// The line width is driven by a [TextPainter] laid out under the same
/// constraints as the visible [Text] (same style, text-direction, text-scale
/// and ellipsis), so it adapts to font scaling, accessibility text scale,
/// localization and two-line wrapping instead of running off into empty space.
class _StrikethroughLabel extends StatelessWidget {
  const _StrikethroughLabel({
    required this.label,
    required this.checked,
    required this.style,
    required this.strikeColor,
  });

  final String label;
  final bool checked;
  final TextStyle style;
  final Color strikeColor;

  @override
  Widget build(BuildContext context) {
    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);
    return AnimatedOpacity(
      duration: CheckableIngredientTile._strikeDuration,
      curve: Curves.easeOut,
      opacity: checked ? 0.62 : 1,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final painter = TextPainter(
            text: TextSpan(text: label, style: style),
            maxLines: 2,
            textDirection: textDirection,
            textScaler: textScaler,
            ellipsis: '…',
          )..layout(maxWidth: constraints.maxWidth);
          // Width of the visible text box — the line must never exceed it.
          final textWidth = painter.width;
          final strikeCenterY = (style.fontSize ?? 15.5) * (style.height ?? 1.3) / 2;

          return TweenAnimationBuilder<double>(
            tween: Tween<double>(begin: 0, end: checked ? 1 : 0),
            duration: CheckableIngredientTile._strikeDuration,
            curve: Curves.easeOutCubic,
            builder: (context, progress, _) {
              final sweep = progress.clamp(0.0, 1.0);
              return Stack(
                clipBehavior: Clip.none,
                children: [
                  Text(
                    label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: style,
                    textScaler: textScaler,
                  ),
                  if (sweep > 0)
                    Positioned(
                      left: 0,
                      top: strikeCenterY - 1,
                      child: SizedBox(
                        // Grows smoothly to exactly the rendered text width.
                        width: textWidth * sweep,
                        height: 1.7,
                        child: DecoratedBox(
                          key: ValueKey('strike-line-$label'),
                          decoration: BoxDecoration(
                            color: strikeColor,
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

/// "n of m ready" confirmation with an animated progress bar, shown above a
/// checklist so every tick gives visible feedback.
class ChecklistProgress extends StatelessWidget {
  const ChecklistProgress({
    super.key,
    required this.checkedCount,
    required this.total,
    this.caption = 'ready',
  });

  final int checkedCount;
  final int total;
  final String caption;

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    final value = total == 0 ? 0.0 : (checkedCount / total).clamp(0.0, 1.0);
    final complete = total > 0 && checkedCount >= total;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              complete ? Icons.check_circle_rounded : Icons.pie_chart_outline,
              size: 16,
              color: complete ? c.olive : c.inkSecondary,
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                complete
                    ? 'All $total ingredients ticked'
                    : '$checkedCount of $total $caption',
                style: context.ui(
                  13,
                  weight: FontWeight.w700,
                  color: complete ? c.olive : c.inkSecondary,
                ),
              ),
            ),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 240),
              transitionBuilder: (child, animation) => ScaleTransition(
                scale: animation,
                child: FadeTransition(opacity: animation, child: child),
              ),
              child: complete
                  ? Icon(
                      Icons.verified_rounded,
                      key: const ValueKey('verified'),
                      size: 18,
                      color: c.olive,
                    )
                  : const SizedBox.shrink(
                      key: ValueKey('progress'),
                    ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(begin: 0, end: value),
            duration: const Duration(milliseconds: 360),
            curve: Curves.easeOutCubic,
            builder: (context, animated, _) => LinearProgressIndicator(
              value: animated,
              minHeight: 7,
              backgroundColor: c.surfaceAlt,
              color: complete ? c.olive : c.primary,
            ),
          ),
        ),
      ],
    );
  }
}
