import "dart:ui" as ui;

import "package:flutter/material.dart";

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
        ? const Color(0xFFE8D7A8).withValues(alpha: .16)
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
                      const Color(0xFF494233).withValues(alpha: .94),
                      const Color(0xFF2D2B24).withValues(alpha: .92),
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
