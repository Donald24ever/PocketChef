import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../../core/theme/theme_extensions.dart';
import '../../../core/utils/haptics.dart';
import '../../../core/widgets/artwork.dart';
import '../../../data/models/scan.dart';

/// Colour code for a detection, matching the confidence tiers shown in the
/// review UI:
///
/// * green  — high confidence (90%+)
/// * orange — solid confidence (at or above [kMinIngredientConfidence])
/// * red    — low confidence (only ever used for <85% items, which are not
///            accepted as results, so never drawn as a box)
Color confidenceColor(double confidence) {
  if (confidence >= 0.90) return const Color(0xFF2FA84F);
  if (confidence >= 0.85) return const Color(0xFFE08A1E);
  return const Color(0xFFD64545);
}

/// Draws an animated bounding box with a confidence label for every detection
/// that carries one. Boxes that fail validation are skipped by the detector, so
/// this never invents a rectangle where nothing was seen.
class DetectedBoxOverlay extends StatelessWidget {
  const DetectedBoxOverlay({
    super.key,
    required this.detections,
    this.selectedName,
    this.onSelect,
  });

  final List<DetectedIngredient> detections;
  final String? selectedName;
  final ValueChanged<DetectedIngredient>? onSelect;

  @override
  Widget build(BuildContext context) {
    final boxed = [
      for (final d in detections)
        if (d.box != null) d,
    ];
    if (boxed.isEmpty) return const SizedBox.shrink();

    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        return Stack(
          clipBehavior: Clip.none,
          children: [
            for (var i = 0; i < boxed.length; i++)
              _marker(context, boxed[i], boxed[i].box!.toRect(size), i),
          ],
        );
      },
    );
  }

  Widget _marker(
    BuildContext context,
    DetectedIngredient ingredient,
    Rect rect,
    int index,
  ) {
    final selected =
        selectedName != null &&
        selectedName!.toLowerCase() == ingredient.name.toLowerCase();
    return Positioned(
      left: rect.left,
      top: rect.top,
      width: rect.width,
      height: rect.height,
      child: _BoxMarker(
            ingredient: ingredient,
            selected: selected,
            onTap: onSelect,
          )
          .animate(delay: (index * 70).ms)
          .fadeIn(duration: 300.ms, curve: Curves.easeOut)
          .scale(
            begin: const Offset(0.92, 0.92),
            end: const Offset(1, 1),
            duration: 340.ms,
            curve: Curves.easeOutBack,
          ),
    );
  }
}

class _BoxMarker extends StatelessWidget {
  const _BoxMarker({
    required this.ingredient,
    required this.selected,
    required this.onTap,
  });

  final DetectedIngredient ingredient;
  final bool selected;
  final ValueChanged<DetectedIngredient>? onTap;

  @override
  Widget build(BuildContext context) {
    final accent = confidenceColor(ingredient.confidence);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap == null
          ? null
          : () {
              Haptics.selection();
              onTap!(ingredient);
            },
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
              decoration: BoxDecoration(
                border: Border.all(
                  color: accent,
                  width: selected ? 3.5 : 2.5,
                ),
                borderRadius: BorderRadius.circular(12),
                color: selected
                    ? accent.withValues(alpha: 0.18)
                    : Colors.transparent,
                boxShadow: [
                  BoxShadow(
                    color: accent.withValues(alpha: selected ? 0.55 : 0.3),
                    blurRadius: selected ? 18 : 9,
                    spreadRadius: selected ? 1 : 0,
                  ),
                ],
              ),
            ),
          ),
          Align(
            alignment: Alignment.topLeft,
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: accent,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 3,
                  ),
                  child: Text(
                    '${ingredient.name} (${(ingredient.confidence * 100).round()}%)',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.ui(
                      11.5,
                      weight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A single scanned photo with its detections drawn on top.
///
/// The photo is laid out at its true aspect ratio so normalised boxes line up
/// exactly, then the boxes fade in. Width is capped so the viewer stays a
/// sensible size on tablets, and the decode is done at a tiny resolution so a
/// high-resolution capture never costs extra memory here.
class ScanDetectionView extends StatefulWidget {
  const ScanDetectionView({
    super.key,
    required this.image,
    required this.detections,
    this.selectedName,
    this.onSelect,
    this.maxWidth = 460,
  });

  final ScanImage image;

  /// Accepted detections belonging to [image] (those with a [NormalizedBox]).
  final List<DetectedIngredient> detections;
  final String? selectedName;
  final ValueChanged<DetectedIngredient>? onSelect;
  final double maxWidth;

  @override
  State<ScanDetectionView> createState() => _ScanDetectionViewState();
}

class _ScanDetectionViewState extends State<ScanDetectionView> {
  static final Map<int, double> _aspectCache = {};

  late Future<double> _aspect;

  @override
  void initState() {
    super.initState();
    _aspect = _resolveAspect();
  }

  @override
  void didUpdateWidget(ScanDetectionView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.image.bytes != widget.image.bytes ||
        oldWidget.image.seed != widget.image.seed) {
      _aspect = _resolveAspect();
    }
  }

  Future<double> _resolveAspect() async {
    final bytes = widget.image.bytes;
    if (bytes == null || bytes.isEmpty) return 4 / 3;
    final key = identityHashCode(bytes);
    final cached = _aspectCache[key];
    if (cached != null) return cached;
    try {
      final codec = await ui.instantiateImageCodec(bytes, targetWidth: 64);
      final frame = await codec.getNextFrame();
      final width = frame.image.width.toDouble();
      final height = frame.image.height.toDouble();
      frame.image.dispose();
      codec.dispose();
      if (width <= 0 || height <= 0) return 4 / 3;
      final aspect = width / height;
      _aspectCache[key] = aspect;
      return aspect;
    } catch (_) {
      return 4 / 3;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: widget.maxWidth,
          maxHeight: 260,
        ),
        child: FutureBuilder<double>(
          future: _aspect,
          builder: (context, snapshot) {
            final aspect = snapshot.data ?? 4 / 3;
            return AspectRatio(
              aspectRatio: aspect,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(22),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _backdrop(),
                    DetectedBoxOverlay(
                      detections: widget.detections,
                      selectedName: widget.selectedName,
                      onSelect: widget.onSelect,
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _backdrop() {
    final bytes = widget.image.bytes;
    if (bytes != null && bytes.isNotEmpty) {
      return Image.memory(
        bytes,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        filterQuality: FilterQuality.medium,
      );
    }
    return DishArtwork(seed: 'photo-${widget.image.seed}', radius: 0);
  }
}
