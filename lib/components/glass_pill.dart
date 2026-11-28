import "dart:ui" as ui;

import "package:flutter/material.dart";
import "package:material_color_utilities/material_color_utilities.dart";

/// Cirro's chrome separates HCT tone 12 (container), 20 (indicator),
/// 90/80 (active/inactive ink). Keep our requested warm olive-gold hue.
class WarmChromePalette {
  static final _tones = TonalPalette.of(96, 18);
  static final top = Color(_tones.get(12));
  static final bottom = Color(_tones.get(10));
  static final indicator = Color(_tones.get(20));
  static final active = Color(_tones.get(90));
  static final inactive = Color(_tones.get(80));
}

class GlassPill extends StatelessWidget {
  const GlassPill({super.key, required this.child, this.warm = false});

  final Widget child;

  /// Bottom chrome uses a quiet champagne tint, not a flat black slab.
  final bool warm;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final warmDark = warm && colors.brightness == Brightness.dark;
    final edge = warmDark
        ? WarmChromePalette.active.withValues(alpha: .075)
        : colors.onSurface.withValues(alpha: .10);
    return ClipPath(
      clipper: const ShapeBorderClipper(shape: StadiumBorder()),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 20, sigmaY: 20),
        child: Material(
          type: MaterialType.transparency,
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: ShapeDecoration(
                shape: StadiumBorder(
              side: BorderSide(color: edge),
            )),
            child: Ink(
              decoration: ShapeDecoration(
                shape: const StadiumBorder(),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    if (warmDark) ...[
                      WarmChromePalette.top.withValues(alpha: .96),
                      WarmChromePalette.bottom.withValues(alpha: .96),
                    ] else ...[
                      colors.surfaceContainerHighest.withValues(alpha: .82),
                      colors.surfaceContainerHigh.withValues(alpha: .56),
                    ],
                  ],
                ),
              ),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}
