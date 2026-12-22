import 'package:flutter/material.dart';

/// Reflows readable tiles as the available width or preferred text size changes.
class AdaptiveTileWrap extends StatelessWidget {
  const AdaptiveTileWrap({
    super.key,
    required this.children,
    required this.minTileWidth,
    required this.maxColumns,
    this.spacing = 8,
  });

  final List<Widget> children;
  final double minTileWidth;
  final int maxColumns;
  final double spacing;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
        final columns =
            ((constraints.maxWidth + spacing) /
                    (minTileWidth * scale + spacing))
                .floor()
                .clamp(1, maxColumns);
        final width =
            (constraints.maxWidth - (columns - 1) * spacing) / columns;
        return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: [
            for (final child in children) SizedBox(width: width, child: child),
          ],
        );
      },
    );
  }
}
