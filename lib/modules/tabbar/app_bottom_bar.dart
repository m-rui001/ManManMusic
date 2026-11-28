import "package:bobomusic/components/glass_pill.dart";
import "package:bobomusic/components/sf_symbol.dart";
import "package:flutter/material.dart";

class MenuData {
  const MenuData({
    required this.label,
    required this.icon,
    required this.activeIcon,
  });

  final String label;
  final IconData icon;
  final IconData activeIcon;
}

class AppBottomBar extends StatelessWidget {
  const AppBottomBar({
    super.key,
    required this.currentIndex,
    this.page,
    required this.menus,
    required this.onItemTap,
  });

  final int currentIndex;
  final double? page;
  final List<MenuData> menus;
  final ValueChanged<int> onItemTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.only(bottom: 11),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 1, 12, 1),
        child: GlassPill(
          warm: true,
          child: SizedBox(
            height: 64,
            child: LayoutBuilder(builder: (context, constraints) {
              const inset = 4.0;
              final count = menus.length;
              final slot = (constraints.maxWidth - inset * 2) / count;
              final progress = (page ?? currentIndex.toDouble())
                  .clamp(0.0, (count - 1).toDouble());
              return Stack(
                children: [
                  Positioned(
                    left: inset + slot * progress,
                    top: inset,
                    bottom: inset,
                    width: slot,
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        color: theme.brightness == Brightness.dark
                            ? WarmChromePalette.indicator
                            : colors.onSurface.withValues(alpha: .10),
                        shape: const StadiumBorder(),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(inset),
                    child: Row(
                      children: [
                        for (var i = 0; i < count; i++)
                          Expanded(
                            child: _destination(context, menus[i], i, progress),
                          ),
                      ],
                    ),
                  ),
                ],
              );
            }),
          ),
        ),
      ),
    );
  }

  Widget _destination(
      BuildContext context, MenuData menu, int index, double progress) {
    final selected = index == currentIndex;
    final distance = (progress - index).abs().clamp(0.0, 1.0);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final active = (1 - distance).clamp(0.0, 1.0);
    final ink = Color.lerp(
        theme.brightness == Brightness.dark
            ? WarmChromePalette.inactive
            : colors.onSurfaceVariant,
        theme.brightness == Brightness.dark
            ? WarmChromePalette.active
            : colors.onSecondaryContainer,
        active)!;
    const shape = StadiumBorder();
    final iconOffset = (progress - index).clamp(-1.0, 1.0) * 2.5 * active;
    return Semantics(
      button: true,
      selected: selected,
      label: menu.label,
      child: Tooltip(
        message: menu.label,
        excludeFromSemantics: true,
        preferBelow: false,
        child: InkWell(
          customBorder: shape,
          onTap: () => onItemTap(index),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Transform.translate(
                  offset: Offset(iconOffset, 0),
                  child: SizedBox.square(
                    dimension: 30,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        Transform.scale(
                          scale: .88 + .12 * (1 - active),
                          child: Icon(menu.icon,
                              color: ink.withValues(alpha: 1 - active),
                              size: 26),
                        ),
                        Transform.scale(
                          scale: .88 + .12 * active,
                          child: menu.activeIcon == Icons.headphones_rounded
                              ? SfSymbol("shareplay",
                                  size: 26,
                                  color: ink.withValues(alpha: active))
                              : Icon(menu.activeIcon,
                                  color: ink.withValues(alpha: active),
                                  size: 26),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
