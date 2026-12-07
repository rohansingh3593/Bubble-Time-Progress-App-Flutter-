import 'dart:math' as math;
import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';

import '../constants/dashboard_themes.dart';

class CalendarPeriodChip extends StatelessWidget {
  const CalendarPeriodChip({
    super.key,
    required this.label,
    required this.minWidth,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final double minWidth;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ConstrainedBox(
      constraints: BoxConstraints(minWidth: minWidth),
      child: ChoiceChip(
        label: Text(label),
        selected: selected,
        showCheckmark: false,
        selectedColor: scheme.primary,
        backgroundColor: scheme.surface,
        labelStyle: TextStyle(
          color: selected ? scheme.onPrimary : scheme.onSurface,
        ),
        onSelected: (_) => onTap(),
      ),
    );
  }
}

class PeriodProgressBubbleMap extends StatelessWidget {
  final DashboardThemeStyle theme;
  final String title;
  final String subtitle;
  final int totalItems;
  final int passedItems;
  final int? currentIndex;
  final int itemsPerRow;
  final String passedLabel;
  final String currentLabel;
  final String remainingLabel;
  final String Function(int index)? tooltipBuilder;
  final String Function(int index)? bubbleLabelBuilder;
  final String Function(int index)? belowLabelBuilder;
  final int? displayItemCount;
  final double minBubbleSize;
  final double maxBubbleSize;

  const PeriodProgressBubbleMap({
    super.key,
    required this.theme,
    required this.title,
    required this.subtitle,
    required this.totalItems,
    required this.passedItems,
    required this.currentIndex,
    required this.itemsPerRow,
    this.passedLabel = 'Passed',
    this.currentLabel = 'Today',
    this.remainingLabel = 'Remaining',
    this.tooltipBuilder,
    this.bubbleLabelBuilder,
    this.belowLabelBuilder,
    this.displayItemCount,
    this.minBubbleSize = 34,
    this.maxBubbleSize = 44,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final visibleItems = displayItemCount ?? totalItems;
    final progress = totalItems == 0
        ? 0.0
        : (passedItems / totalItems).clamp(0.0, 1.0).toDouble();
    final passedColor = Color.alphaBlend(
      theme.primary.withValues(alpha: 0.30),
      scheme.surface,
    );
    final remainingColor = Color.alphaBlend(
      scheme.onSurface.withValues(alpha: 0.08),
      scheme.surface,
    );
    const spacing = 4.0;

    final summary = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(
            title,
            style: text.titleMedium?.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '${(progress * 100).round()}%',
          style: text.headlineMedium?.copyWith(
            fontWeight: FontWeight.w500,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 4),
        Text(
          subtitle,
          style: text.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 8),
        LinearProgressIndicator(
          value: progress,
          minHeight: 4,
          borderRadius: BorderRadius.circular(4),
          color: theme.primary,
          backgroundColor: remainingColor,
        ),
      ],
    );

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 600;
          final spacingWidth = spacing * (itemsPerRow - 1);
          final idealGridWidth = maxBubbleSize * itemsPerRow + spacingWidth;
          final availableWidth = math.min(constraints.maxWidth, idealGridWidth);
          final cellWidth = math
              .max(0.0, (availableWidth - spacingWidth) / itemsPerRow)
              .floorToDouble();
          final gridWidth = cellWidth * itemsPerRow + spacingWidth;
          final bubbleSize = cellWidth < minBubbleSize
              ? cellWidth
              : cellWidth.clamp(minBubbleSize, maxBubbleSize).toDouble();
          final grid = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: gridWidth,
                child: Wrap(
                  spacing: spacing,
                  runSpacing: belowLabelBuilder == null ? spacing : 8,
                  children: List.generate(visibleItems, (index) {
                    if (index >= totalItems) {
                      return SizedBox(width: cellWidth, height: bubbleSize);
                    }
                    final isCurrent = index == currentIndex;
                    final hasPassed = index < passedItems;
                    final label =
                        bubbleLabelBuilder?.call(index) ?? '${index + 1}';
                    final belowLabel = belowLabelBuilder?.call(index);
                    return Tooltip(
                      message: tooltipBuilder?.call(index) ?? '${index + 1}',
                      child: SizedBox(
                        width: cellWidth,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: bubbleSize,
                              height: bubbleSize,
                              alignment: Alignment.center,
                              padding: const EdgeInsets.all(4),
                              decoration: BoxDecoration(
                                color: isCurrent
                                    ? scheme.surface
                                    : hasPassed
                                        ? passedColor
                                        : remainingColor,
                                shape: BoxShape.circle,
                                border: isCurrent
                                    ? Border.all(color: theme.primary, width: 2)
                                    : null,
                              ),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  label,
                                  textAlign: TextAlign.center,
                                  style: text.bodySmall?.copyWith(
                                    color: scheme.onSurface,
                                    height: 1.1,
                                    fontWeight: isCurrent
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures()
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            if (belowLabel != null) ...[
                              const SizedBox(height: 4),
                              Text(
                                belowLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: text.bodySmall
                                    ?.copyWith(color: scheme.onSurfaceVariant),
                              ),
                            ],
                          ],
                        ),
                      ),
                    );
                  }),
                ),
              ),
              const SizedBox(height: 12),
              ProgressBubbleLegend(
                passedColor: passedColor,
                currentOutline: theme.primary,
                remainingColor: remainingColor,
                passedLabel: passedLabel,
                currentLabel: currentLabel,
                remainingLabel: remainingLabel,
              ),
            ],
          );
          if (wide) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: summary),
                const SizedBox(width: 32),
                SizedBox(width: math.max(gridWidth, 320), child: grid),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              summary,
              const SizedBox(height: 16),
              grid,
            ],
          );
        },
      ),
    );
  }
}

class ProgressBubbleLegend extends StatelessWidget {
  const ProgressBubbleLegend({
    super.key,
    required this.passedColor,
    required this.currentOutline,
    required this.remainingColor,
    this.passedLabel = 'Passed',
    this.currentLabel = 'Today',
    this.remainingLabel = 'Remaining',
  });

  final Color passedColor;
  final Color currentOutline;
  final Color remainingColor;
  final String passedLabel;
  final String currentLabel;
  final String remainingLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Wrap(
      spacing: 12,
      runSpacing: 8,
      children: [
        for (final (label, fill, outline) in [
          (passedLabel, passedColor, null),
          (currentLabel, theme.colorScheme.surface, currentOutline),
          (remainingLabel, remainingColor, null),
        ])
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  color: fill,
                  shape: BoxShape.circle,
                  border: outline == null
                      ? null
                      : Border.all(color: outline, width: 2),
                ),
              ),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  label,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
      ],
    );
  }
}
