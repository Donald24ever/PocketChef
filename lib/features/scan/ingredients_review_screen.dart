import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../../core/theme/theme_extensions.dart';
import '../../core/utils/haptics.dart';
import '../../core/widgets/artwork.dart';
import '../../core/widgets/buttons.dart';
import '../../core/widgets/chips.dart';
import '../../core/widgets/text_fields.dart';
import '../../data/models/scan.dart';
import '../../state/app_state_provider.dart';
import '../../state/domain_providers.dart';
import 'widgets/detection_overlay.dart';

class IngredientsReviewScreen extends ConsumerStatefulWidget {
  const IngredientsReviewScreen({super.key});

  @override
  ConsumerState<IngredientsReviewScreen> createState() =>
      _IngredientsReviewScreenState();
}

class _IngredientsReviewScreenState
    extends ConsumerState<IngredientsReviewScreen> {
  final _manual = TextEditingController();
  bool _finding = false;

  /// Index of the photo currently shown in the viewer.
  int _imageIndex = 0;

  /// Name of the tapped ingredient, if any. Drives the highlight and the
  /// Keep/Remove card.
  String? _selected;

  @override
  void dispose() {
    _manual.dispose();
    super.dispose();
  }

  Future<void> _findRecipes() async {
    if (_finding) return;
    setState(() => _finding = true);
    Haptics.medium();
    try {
      final session = ref.read(scanProvider);
      if (session.detected.isNotEmpty) {
        ref.read(pantryProvider.notifier).addFromDetected(session.detected);
      }
      // Resolve the match-up before navigating so the results screen opens
      // ready. An empty list is fine: the results screen shows the "no suitable
      // meals" guidance with its own next steps (scan more / add by hand).
      await ref.read(scanSuggestionsProvider.future);
      if (!mounted) return;
      ref.read(recentScanProvider.notifier).dismiss();
      context.go('/recipes?source=scan');
    } catch (_) {
      if (mounted) {
        setState(() => _finding = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Finding recipes failed. Retry?')),
        );
      }
    }
  }

  void _restartScan() {
    Haptics.medium();
    ref.read(scanProvider.notifier).freshStart();
    if (context.canPop()) context.pop();
    context.push('/scan');
  }

  void _select(DetectedIngredient ingredient) {
    setState(() {
      _selected = ingredient.name.toLowerCase() == _selected?.toLowerCase()
          ? null
          : ingredient.name;
    });
  }

  void _remove(String name) {
    Haptics.light();
    ref.read(scanProvider.notifier).removeDetected(name);
    setState(() {
      if (_selected?.toLowerCase() == name.toLowerCase()) _selected = null;
    });
  }

  Future<void> _addPhotos() async {
    Haptics.light();
    final source = await showModalBottomSheet<String>(
      context: context,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          16,
          20,
          20 + MediaQuery.viewInsetsOf(sheetContext).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Add a photo', style: context.serif(20)),
            const SizedBox(height: 16),
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('Take a photo'),
              onTap: () => Navigator.of(sheetContext).pop('camera'),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Choose from library'),
              onTap: () => Navigator.of(sheetContext).pop('library'),
            ),
            ListTile(
              leading: const Icon(Icons.restart_alt_rounded),
              title: const Text('Start a new scan'),
              onTap: () => Navigator.of(sheetContext).pop('restart'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || source == null) return;

    if (source == 'restart') {
      _restartScan();
      return;
    }

    if (source == 'camera') {
      context.push('/scan', extra: 'keep');
      return;
    }

    try {
      final picked = await ImagePicker().pickMultiImage();
      if (picked.isEmpty) return;
      final notifier = ref.read(scanProvider.notifier);
      final batch = <ScanImage>[];
      for (var i = 0; i < picked.length; i++) {
        final bytes = await picked[i].readAsBytes();
        batch.add(
          ScanImage(bytes: bytes, seed: ScanImageId.next(), label: 'Library'),
        );
      }
      await notifier.addAndAnalyzeMany(batch);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open the photo library.')),
        );
      }
    }
  }

  DetectedIngredient? _selectedItem(ScanSession session) {
    final name = _selected;
    if (name == null) return null;
    for (final item in session.detected) {
      if (item.name.toLowerCase() == name.toLowerCase()) return item;
    }
    return null;
  }

  List<DetectedIngredient> _boxesFor(ScanSession session, ScanImage image) => [
    for (final item in session.detected)
      if (item.box != null && item.sourceSeed == image.seed) item,
  ];

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    final session = ref.watch(scanProvider);
    final profile = ref.watch(appStateProvider).value?.profile;
    final detected = session.detected;

    if (detected.isEmpty && session.phase != ScanPhase.analyzing) {
      return Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.close_rounded),
            onPressed: () {
              if (context.canPop()) context.pop();
            },
          ),
        ),
        body: Center(
          child: NoIngredientsView(
            onScan: () => context.push('/scan'),
            onAddManual: (name) =>
                ref.read(scanProvider.notifier).addManual(name),
          ),
        ),
      );
    }

    final images = session.images;
    final imageIndex = images.isEmpty
        ? 0
        : _imageIndex.clamp(0, images.length - 1);
    final currentImage = images.isEmpty ? null : images[imageIndex];
    final selectedItem = _selectedItem(session);
    final boxCount = detected.where((d) => d.box != null).length;

    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(context.hPad, 8, 8, 0),
              child: Row(
                children: [
                  RoundIconButton(
                    icon: Icons.close_rounded,
                    onTap: () {
                      Haptics.light();
                      if (context.canPop()) context.pop();
                    },
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'We found these ingredients',
                          style: context.serif(26),
                        ),
                        Text(
                          '${detected.length} detected in ${session.images.length} '
                          '${session.images.length == 1 ? 'photo' : 'photos'}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.ui(13.5, color: c.inkSecondary),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Expanded(
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(context.hPad, 0, context.hPad, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (currentImage != null)
                      ScanDetectionView(
                        image: currentImage,
                        detections: _boxesFor(session, currentImage),
                        selectedName: _selected,
                        onSelect: _select,
                      ),
                    if (boxCount > 0) ...[
                      const SizedBox(height: 10),
                      Center(
                        child: Text(
                          'Tap a box to keep or remove it',
                          style: context.ui(12.5, color: c.inkTertiary),
                        ),
                      ),
                    ],
                    if (images.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      SizedBox(
                        height: 84,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          children: [
                            for (var i = 0; i < images.length; i++)
                              Padding(
                                padding: const EdgeInsets.only(right: 10),
                                child: PressScale(
                                  onTap: () {
                                    Haptics.selection();
                                    setState(() {
                                      _imageIndex = i;
                                      _selected = null;
                                    });
                                  },
                                  child: Container(
                                    width: 84,
                                    height: 84,
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(16),
                                      border: Border.all(
                                        color: i == imageIndex
                                            ? c.primary
                                            : c.hairline,
                                        width: i == imageIndex ? 2.5 : 1,
                                      ),
                                    ),
                                    clipBehavior: Clip.antiAlias,
                                    child: images[i].hasBytes
                                        ? Image.memory(
                                            images[i].bytes!,
                                            fit: BoxFit.cover,
                                          )
                                        : DishArtwork(
                                            seed: 'photo-${images[i].seed}',
                                            radius: 0,
                                          ),
                                  ),
                                ),
                              ),
                            PressScale(
                              onTap: _addPhotos,
                              child: Container(
                                width: 84,
                                height: 84,
                                decoration: BoxDecoration(
                                  color: c.surface,
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(color: c.hairline),
                                ),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(
                                      Icons.add_a_photo_rounded,
                                      size: 21,
                                      color: c.inkSecondary,
                                    ),
                                    const SizedBox(height: 6),
                                    Text(
                                      'Add',
                                      style: context.ui(
                                        12,
                                        weight: FontWeight.w600,
                                        color: c.inkSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    if (session.phase == ScanPhase.analyzing)
                      Row(
                        children: [
                          const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            'Updating ingredients…',
                            style: context.ui(13.5, color: c.inkSecondary),
                          ),
                        ],
                      )
                    else if (detected.isNotEmpty)
                      Row(
                            children: [
                              const Icon(
                                Icons.check_circle_rounded,
                                size: 18,
                                color: Color(0xFF5E8B57),
                              ),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  boxCount > 0
                                      ? 'Ingredient detection successful'
                                      : 'Ingredients confirmed',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: context.ui(
                                    13.5,
                                    weight: FontWeight.w600,
                                    color: c.olive,
                                  ),
                                ),
                              ),
                            ],
                          )
                          .animate()
                          .fadeIn(duration: 300.ms, curve: Curves.easeOut)
                          .slideY(
                            begin: 0.25,
                            end: 0,
                            duration: 300.ms,
                            curve: Curves.easeOutCubic,
                          ),
                    if (selectedItem != null) ...[
                      const SizedBox(height: 14),
                      _SelectionCard(
                        ingredient: selectedItem,
                        onKeep: () {
                          Haptics.selection();
                          setState(() => _selected = null);
                        },
                        onRemove: () => _remove(selectedItem.name),
                      ),
                    ],
                    const SizedBox(height: 18),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        for (var i = 0; i < detected.length; i++)
                          IngredientChip(
                                label: detected[i].name,
                                confidence: detected[i].isManual
                                    ? null
                                    : detected[i].confidence,
                                onDelete: () => _remove(detected[i].name),
                              )
                              .animate()
                              .fadeIn(
                                duration: 240.ms,
                                delay: (i * 50).ms,
                                curve: Curves.easeOut,
                              )
                              .slideY(
                                begin: 0.2,
                                end: 0,
                                duration: 240.ms,
                                delay: (i * 50).ms,
                                curve: Curves.easeOutCubic,
                              ),
                      ],
                    ),
                    if (session.lowConfidence.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: c.surface,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: c.hairline),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.help_outline_rounded,
                              size: 18,
                              color: c.inkSecondary,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'The model made unsure guesses that were not '
                                'confirmed (${session.lowConfidence.join(', ')}). '
                                'Only add them if you can actually see them.',
                                style: context.ui(
                                  13,
                                  color: c.inkSecondary,
                                  height: 1.45,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 22),
                    Row(
                      children: [
                        Expanded(
                          child: AppTextField(
                            controller: _manual,
                            hint: 'Add something we missed',
                            textInputAction: TextInputAction.done,
                            onSubmitted: (value) {
                              if (value.trim().isEmpty) return;
                              ref.read(scanProvider.notifier).addManual(value);
                              _manual.clear();
                              Haptics.light();
                            },
                          ),
                        ),
                        const SizedBox(width: 10),
                        Semantics(
                          button: true,
                          label: 'Add ingredient',
                          child: PressScale(
                            onTap: () {
                              if (_manual.text.trim().isEmpty) return;
                              ref
                                  .read(scanProvider.notifier)
                                  .addManual(_manual.text);
                              _manual.clear();
                              Haptics.light();
                            },
                            child: Container(
                              width: 54,
                              height: 54,
                              decoration: BoxDecoration(
                                color: c.ink,
                                borderRadius: BorderRadius.circular(16),
                              ),
                              child: Icon(
                                Icons.add_rounded,
                                color: c.background,
                                size: 26,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (profile != null && profile.diets.isNotEmpty) ...[
                      const SizedBox(height: 20),
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: c.oliveSoft,
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.eco_outlined, size: 19, color: c.olive),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Matching recipes for: '
                                '${profile.diets.map((d) => d.label).join(', ')}',
                                style: context.ui(
                                  13.5,
                                  weight: FontWeight.w600,
                                  color: c.olive,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 26),
                    Text(
                      'LOOKS RIGHT?',
                      style: context.ui(
                        11.5,
                        weight: FontWeight.w700,
                        color: c.inkTertiary,
                        letterSpacing: 1.5,
                      ),
                    ),
                    const SizedBox(height: 12),
                    PrimaryButton(
                      label: 'Find recipes',
                      loading: _finding,
                      icon: Icons.auto_awesome_rounded,
                      onTap: _finding ? null : _findRecipes,
                    ),
                    const SizedBox(height: 8),
                    Center(
                      child: TextButton(
                        onPressed: _finding ? null : _restartScan,
                        child: Text(
                          'Start a new scan',
                          style: context.ui(
                            14.5,
                            weight: FontWeight.w600,
                            color: c.inkSecondary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The card shown when a bounding box is tapped: the ingredient name, its
/// confidence, and the two corrective actions.
class _SelectionCard extends StatelessWidget {
  const _SelectionCard({
    required this.ingredient,
    required this.onKeep,
    required this.onRemove,
  });

  final DetectedIngredient ingredient;
  final VoidCallback onKeep;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    final accent = confidenceColor(ingredient.confidence);
    return Container(
          padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: accent.withValues(alpha: 0.5)),
          ),
          child: Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: accent,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  ingredient.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.ui(15, weight: FontWeight.w700),
                ),
              ),
              Text(
                '${(ingredient.confidence * 100).round()}%',
                style: context.ui(13, color: c.inkTertiary),
              ),
              const SizedBox(width: 4),
              TextButton(
                onPressed: onKeep,
                style: TextButton.styleFrom(
                  foregroundColor: c.olive,
                  visualDensity: VisualDensity.compact,
                ),
                child: const Text('Keep'),
              ),
              TextButton(
                onPressed: onRemove,
                style: TextButton.styleFrom(
                  foregroundColor: c.error,
                  visualDensity: VisualDensity.compact,
                ),
                child: const Text('Remove'),
              ),
            ],
          ),
        )
        .animate()
        .fadeIn(duration: 200.ms, curve: Curves.easeOut)
        .slideY(
          begin: 0.2,
          end: 0,
          duration: 220.ms,
          curve: Curves.easeOutCubic,
        );
  }
}

class NoIngredientsView extends StatefulWidget {
  const NoIngredientsView({
    super.key,
    required this.onScan,
    required this.onAddManual,
  });

  final VoidCallback onScan;
  final ValueChanged<String> onAddManual;

  @override
  State<NoIngredientsView> createState() => _NoIngredientsViewState();
}

class _NoIngredientsViewState extends State<NoIngredientsView> {
  final _manual = TextEditingController();

  @override
  void dispose() {
    _manual.dispose();
    super.dispose();
  }

  void _add() {
    final value = _manual.text.trim();
    if (value.isEmpty) return;
    widget.onAddManual(value);
    _manual.clear();
    Haptics.light();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    return Padding(
      padding: EdgeInsets.all(context.hPad),
      child: Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 88,
                height: 88,
                decoration: BoxDecoration(
                  color: c.oliveSoft,
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.search_off_rounded, size: 38, color: c.olive),
              ),
              const SizedBox(height: 22),
              Text('No cooking ingredients detected', style: context.serif(22)),
              const SizedBox(height: 10),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 300),
                child: Text(
                  'Try scanning your fridge, cupboard, worktop, or ingredients '
                  'directly — with good light and no blur.',
                  textAlign: TextAlign.center,
                  style: context.ui(15, color: c.inkSecondary, height: 1.5),
                ),
              ),
              const SizedBox(height: 24),
              PrimaryButton(
                label: 'Scan again',
                expanded: false,
                icon: Icons.camera_alt_rounded,
                onTap: widget.onScan,
              ),
              const SizedBox(height: 20),
              Text(
                'Or add an ingredient yourself',
                style: context.ui(13, color: c.inkSecondary),
              ),
              const SizedBox(height: 10),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Row(
                  children: [
                    Expanded(
                      child: AppTextField(
                        controller: _manual,
                        hint: 'e.g. onions',
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) => _add(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filledTonal(
                      onPressed: _add,
                      icon: const Icon(Icons.add_rounded),
                      tooltip: 'Add ingredient',
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
