import "dart:async";
import "dart:math";

import "package:bobomusic/modules/player/player_card/vinyl_matcher.dart";
import "package:flutter/material.dart";

/// Real GZ record texture, with the current cover as its circular center label.
class VinylRecordWidget extends StatefulWidget {
  final ImageInfo? imageInfo;
  final ImageProvider? imageProvider;
  final String errorCoverUrl;
  final bool isPlaying;

  const VinylRecordWidget(
      {super.key,
      required this.imageInfo,
      required this.imageProvider,
      required this.errorCoverUrl,
      required this.isPlaying});

  @override
  VinylRecordWidgetState createState() => VinylRecordWidgetState();
}

class VinylRecordWidgetState extends State<VinylRecordWidget>
    with SingleTickerProviderStateMixin {
  late final _rotation =
      AnimationController(duration: const Duration(seconds: 30), vsync: this);
  VinylMatch _match = VinylMatcher.fallback;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_matchCover());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncRotation();
  }

  @override
  void didUpdateWidget(covariant VinylRecordWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isPlaying != widget.isPlaying) _syncRotation();
    if (oldWidget.imageInfo?.image != widget.imageInfo?.image) {
      unawaited(_matchCover());
    }
  }

  Future<void> _matchCover() async {
    final request = ++_request;
    _match = VinylMatcher.fallback;
    // Clone ownership: the card can dispose its image while matching is in flight.
    final image = widget.imageInfo?.image.clone();
    if (image == null) return;
    try {
      final match = await VinylMatcher.forImage(image);
      if (mounted && request == _request) setState(() => _match = match);
    } catch (_) {
      // Use the bundled neutral record if artwork/quantization is unavailable.
    } finally {
      image.dispose();
    }
  }

  void _syncRotation() {
    final rotate = widget.isPlaying &&
        TickerMode.of(context) &&
        !MediaQuery.disableAnimationsOf(context);
    if (rotate && !_rotation.isAnimating) {
      _rotation.repeat();
    } else if (!rotate && _rotation.isAnimating) {
      _rotation.stop();
    }
  }

  @override
  void dispose() {
    _request++;
    _rotation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (context, constraints) {
        final size = min(constraints.maxWidth, constraints.maxHeight);
        if (size <= 0) return const SizedBox.shrink();
        final pixels = (size * MediaQuery.devicePixelRatioOf(context))
            .round()
            .clamp(64, 1400);
        final label = widget.imageProvider ?? AssetImage(widget.errorCoverUrl);
        return Center(
            child: SizedBox.square(
                dimension: size,
                child: RepaintBoundary(
                  child: RotationTransition(
                      turns: _rotation,
                      child: Stack(alignment: Alignment.center, children: [
                        // Keep texture transparency intact; color-filter offsets affect RGB only.
                        SizedBox.square(
                            dimension: size * .94,
                            child: DecoratedBox(
                              decoration: const BoxDecoration(
                                  shape: BoxShape.circle,
                                  boxShadow: [
                                    BoxShadow(
                                        color: Color(0x44000000),
                                        blurRadius: 18,
                                        offset: Offset(0, 6)),
                                  ]),
                              child: ColorFiltered(
                                  colorFilter: _match.filter,
                                  child: Image.asset(
                                    _match.asset,
                                    cacheWidth: pixels,
                                    fit: BoxFit.contain,
                                    errorBuilder: (_, __, ___) =>
                                        const DecoratedBox(
                                            decoration: BoxDecoration(
                                                color: Color(0xFF202024),
                                                shape: BoxShape.circle)),
                                  )),
                            )),
                        ClipOval(
                            child: SizedBox.square(
                                dimension: size * .29,
                                child: Image(
                                  image: ResizeImage(label,
                                      width: (pixels * .3).round()),
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, __, ___) => Image.asset(
                                      widget.errorCoverUrl,
                                      fit: BoxFit.cover),
                                ))),
                        Container(
                            width: size * .025,
                            height: size * .025,
                            decoration: const BoxDecoration(
                                color: Color(0xFF181819),
                                shape: BoxShape.circle)),
                      ])),
                )));
      });
}
