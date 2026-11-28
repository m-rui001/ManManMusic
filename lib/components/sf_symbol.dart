import "package:flutter/material.dart";
import "package:flutter_svg/flutter_svg.dart";

/// Bundled SF outline with theme-aware tint. Animation belongs to the enclosing
/// button/selected-state transition, so reduced motion remains under Flutter.
class SfSymbol extends StatelessWidget {
  const SfSymbol(this.name,
      {super.key, this.size, this.color, this.quarterTurns = 0});
  final String name;
  final double? size;
  final Color? color;
  final int quarterTurns;

  @override
  Widget build(BuildContext context) {
    final icon = IconTheme.of(context);
    final dimension = size ?? icon.size ?? 24;
    return SizedBox.square(
        dimension: dimension,
        child: Padding(
          padding: EdgeInsets.all(dimension * .09),
          child: RotatedBox(
              quarterTurns: quarterTurns,
              child: SvgPicture.asset(
                "assets/symbols/$name.svg",
                colorFilter: ColorFilter.mode(
                    color ??
                        icon.color ??
                        Theme.of(context).colorScheme.onSurface,
                    BlendMode.srcIn),
              )),
        ));
  }
}
