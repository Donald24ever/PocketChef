import 'dart:async';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../../core/theme/theme_extensions.dart';
import '../../core/utils/haptics.dart';
import '../../core/utils/pipeline_log.dart';
import '../../core/widgets/artwork.dart';
import '../../core/widgets/buttons.dart';
import '../../data/models/scan.dart';
import '../../state/domain_providers.dart';

class ScannerScreen extends ConsumerStatefulWidget {
  const ScannerScreen({super.key, this.keepPrevious = false});

  final bool keepPrevious;

  @override
  ConsumerState<ScannerScreen> createState() => _ScannerScreenState();
}

class _ScannerScreenState extends ConsumerState<ScannerScreen> {
  CameraController? _camera;
  bool _initializing = true;
  bool _hasCamera = false;
  bool _busy = false;

  /// Number of ingredients the last scan found, held for a short confirmation
  /// beat before opening the results. Null while no scan has just succeeded.
  int? _found;

  @override
  void initState() {
    super.initState();
    if (!widget.keepPrevious) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ref.read(scanProvider.notifier).freshStart();
      });
    }
    _initCamera();
  }

  Future<void> _initCamera() async {
    setState(() {
      _initializing = true;
      _hasCamera = false;
    });
    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        setState(() => _initializing = false);
        return;
      }
      final camera = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );
      final controller = CameraController(
        camera,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.jpeg,
      );
      await controller.initialize();
      if (!mounted) {
        await controller.dispose();
        return;
      }
      setState(() {
        _camera = controller;
        _hasCamera = true;
        _initializing = false;
      });
    } catch (_) {
      if (mounted) setState(() => _initializing = false);
    }
  }

  @override
  void dispose() {
    _camera?.dispose();
    super.dispose();
  }

  Future<void> _capture() async {
    if (_busy) return;
    _busy = true;
    Haptics.medium();
    setState(() => _found = null);
    try {
      final Uint8List bytes;
      try {
        final controller = _camera;
        if (controller == null || !controller.value.isInitialized) {
          throw StateError('Camera is not ready.');
        }
        final file = await controller.takePicture();
        PipelineLog.step(
          'camera.capture',
          'photo saved',
          {'path': file.path},
        );
        bytes = await file.readAsBytes();
        if (bytes.isEmpty) {
          throw StateError('Captured photo is empty.');
        }
        PipelineLog.step('camera.read', 'bytes ready', {
          'bytes': bytes.length,
          'path': file.path,
        });
      } catch (error, stack) {
        // A real camera failure must end as a camera problem, never as a
        // fabricated demo scan or a blamed network.
        PipelineLog.failure('camera.capture', error, stack: stack, reported: true);
        ref.read(scanProvider.notifier).failScan(ScanIssue.cameraUnavailable);
        return;
      }

      final image = ScanImage(
        bytes: bytes,
        seed: DateTime.now().millisecondsSinceEpoch % 10007,
        label: 'Camera',
      );
      await ref.read(scanProvider.notifier).addAndAnalyze(image);
      await _openResults();
    } finally {
      _busy = false;
    }
  }

  /// After a detection pass, hold a brief "found" confirmation when ingredients
  /// were detected, then move on. Only a successful detection ever shows the
  /// confirmation — a scan that found nothing goes straight to its recovery
  /// copy, and an in-flight scan keeps showing the progress messages.
  Future<void> _openResults() async {
    if (!mounted) return;
    final session = ref.read(scanProvider);
    if (session.phase != ScanPhase.ready) return;
    if (session.detected.isNotEmpty) {
      setState(() => _found = session.detected.length);
      await Future<void>.delayed(const Duration(milliseconds: 800));
      if (!mounted) return;
    }
    if (widget.keepPrevious) {
      if (context.canPop()) context.pop();
    } else {
      context.pushReplacement('/scan/review');
    }
  }

  Future<void> _pickPhotos() async {
    if (_busy) return;
    _busy = true;
    Haptics.light();
    setState(() => _found = null);
    try {
      final picked = await ImagePicker().pickMultiImage();
      if (picked.isEmpty) return;
      final notifier = ref.read(scanProvider.notifier);
      for (var i = 0; i < picked.length; i++) {
        final bytes = await picked[i].readAsBytes();
        if (bytes.isEmpty) {
          PipelineLog.failure(
            'library.read',
            'picked photo is empty',
            fields: {'path': picked[i].path},
          );
          notifier.failScan(ScanIssue.photoInvalid);
          return;
        }
        PipelineLog.step('camera.read', 'library bytes ready', {
          'bytes': bytes.length,
          'path': picked[i].path,
        });
        await notifier.addAndAnalyze(
          ScanImage(
            bytes: bytes,
            seed: (DateTime.now().millisecondsSinceEpoch + i * 977) % 10007,
            label: 'Library',
          ),
        );
      }
      await _openResults();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open the photo library.')),
        );
      }
    } finally {
      _busy = false;
    }
  }

  Future<void> _demoScan() async {
    if (_busy) return;
    _busy = true;
    Haptics.medium();
    setState(() => _found = null);
    try {
      await ref
          .read(scanProvider.notifier)
          .addAndAnalyze(const ScanImage(seed: 42, label: 'Demo'));
      await _openResults();
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(scanProvider);

    return Scaffold(
      backgroundColor: const Color(0xFF141210),
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (_hasCamera && _camera != null)
            CameraPreview(_camera!)
          else
            _FallbackView(
              initializing: _initializing,
              onDemo: _demoScan,
              onPick: _pickPhotos,
            ),
          if (_hasCamera) const _ViewfinderOverlay(),
          SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  child: Row(
                    children: [
                      Semantics(
                        button: true,
                        label: 'Close scanner',
                        child: _GlassIconButton(
                          icon: Icons.close_rounded,
                          onTap: () {
                            Haptics.light();
                            if (context.canPop()) context.pop();
                          },
                        ),
                      ),
                      Expanded(
                        child: Text(
                          'Scan your kitchen',
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.ui(
                            15,
                            weight: FontWeight.w700,
                            color: const Color(0xFFFFFBF4),
                          ),
                        ),
                      ),
                      const SizedBox(width: 48),
                    ],
                  ),
                ),
                const Spacer(),
                if (_hasCamera) ...[
                  Text(
                    'Fridge, freezer, shelf or a single item',
                    style: context.ui(
                      13.5,
                      color: const Color(0xFFFFFBF4).withValues(alpha: 0.75),
                    ),
                  ),
                  const SizedBox(height: 18),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 32),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        _GlassIconButton(
                          icon: Icons.photo_library_outlined,
                          onTap: _pickPhotos,
                          tooltip: 'Pick photos',
                        ),
                        _ShutterButton(onPressed: _capture),
                        _GlassIconButton(
                          icon: Icons.tips_and_updates_outlined,
                          onTap: () => _showTips(context),
                          tooltip: 'Scanning tips',
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 44),
                ] else
                  const SizedBox(height: 120),
              ],
            ),
          ),
          if (_found != null)
            _FoundOverlay(count: _found!)
          else if (session.phase == ScanPhase.analyzing)
            const _AnalyzingOverlay(),
          if (session.phase == ScanPhase.failed)
            _ScanProblemOverlay(
              icon: _recoveryFor(session.issue).icon,
              title: _recoveryFor(session.issue).title,
              message: session.error ?? 'Something went wrong.',
              hints: _recoveryFor(session.issue).hints,
              onPrimary: () {
                Haptics.light();
                switch (session.issue) {
                  // Retry against the same captured photo(s).
                  case ScanIssue.none:
                  case ScanIssue.networkUnavailable:
                  case ScanIssue.apiUnavailable:
                  case ScanIssue.rateLimited:
                    ref.read(scanProvider.notifier).analyzeExistingImages();
                  // Ask for a fresh photo; the old one is unusable.
                  case ScanIssue.cameraUnavailable:
                  case ScanIssue.photoInvalid:
                  case ScanIssue.photoTooLarge:
                  case ScanIssue.lowImageQuality:
                  case ScanIssue.noFoodIngredients:
                    ref.read(scanProvider.notifier).freshStart();
                  // Not much we can retry — take another path.
                  case ScanIssue.authenticationFailed:
                  case ScanIssue.detectionUnavailable:
                    context.pushReplacement('/scan/review');
                }
              },
              primaryLabel: _recoveryFor(session.issue).primaryLabel,
              onClose: () {
                Haptics.light();
                if (context.canPop()) context.pop();
              },
            ),
        ],
      ),
    );
  }

  /// The recovery copy for each failure, keyed by the real cause. Titles and
  /// labels sit next to the issue so the overlay reads how the scanner ended.
  _ScanRecovery _recoveryFor(ScanIssue issue) => switch (issue) {
    ScanIssue.none => const _ScanRecovery(
      icon: Icons.error_outline_rounded,
      title: 'We hit a snag',
      hints: [],
      primaryLabel: 'Try again',
    ),
    ScanIssue.cameraUnavailable => const _ScanRecovery(
      icon: Icons.photo_camera_back_outlined,
      title: 'The camera could not take the photo',
      hints: [
        'Close other apps using the camera',
        'Retake the photo',
      ],
      primaryLabel: 'Scan again',
    ),
    ScanIssue.photoInvalid => const _ScanRecovery(
      icon: Icons.broken_image_outlined,
      title: 'This photo could not be processed',
      hints: [
        'Try taking another photo',
        'Make sure the photo is not corrupted',
      ],
      primaryLabel: 'Scan again',
    ),
    ScanIssue.photoTooLarge => const _ScanRecovery(
      icon: Icons.image_not_supported_outlined,
      title: 'Photo is too large to process',
      hints: [
        'Take a closer photo',
        'Pick a smaller picture',
      ],
      primaryLabel: 'Scan again',
    ),
    ScanIssue.lowImageQuality => const _ScanRecovery(
      icon: Icons.blur_on_rounded,
      title: 'Image quality is too low',
      hints: [
        'Hold steady and avoid blur',
        'Add more light',
        'Avoid glare and washed-out shots',
        'Fill the frame with the ingredients',
      ],
      primaryLabel: 'Scan again',
    ),
    ScanIssue.noFoodIngredients => const _ScanRecovery(
      icon: Icons.search_off_rounded,
      title: 'No cooking ingredients detected',
      hints: [
        'Point at your fridge, cupboard or worktop',
        'Move closer to the ingredients',
        'Make sure the ingredients are clearly visible',
      ],
      primaryLabel: 'Scan again',
    ),
    ScanIssue.networkUnavailable => const _ScanRecovery(
      icon: Icons.wifi_off_rounded,
      title: 'No internet connection detected',
      hints: [
        'Check Wi-Fi or mobile data',
        'Retry the scan when you are back online',
      ],
      primaryLabel: 'Retry Scan',
    ),
    ScanIssue.apiUnavailable => const _ScanRecovery(
      icon: Icons.cloud_off_rounded,
      title: 'Ingredient detection is temporarily unavailable',
      hints: [
        'The service may be briefly down',
        'Try again in a moment',
      ],
      primaryLabel: 'Retry Scan',
    ),
    ScanIssue.rateLimited => const _ScanRecovery(
      icon: Icons.schedule_rounded,
      title: 'Ingredient detection is busy right now',
      hints: [
        'Too many scans at once',
        'Try again in a moment',
      ],
      primaryLabel: 'Retry Scan',
    ),
    ScanIssue.authenticationFailed => const _ScanRecovery(
      icon: Icons.key_off_outlined,
      title: 'Ingredient detection is not set up',
      hints: [
        'The scanner cannot connect to its service',
        'Add ingredients by hand instead',
      ],
      primaryLabel: 'Add ingredients manually',
    ),
    ScanIssue.detectionUnavailable => const _ScanRecovery(
      icon: Icons.no_photography_outlined,
      title: 'Live scanning is not available',
      hints: [
        'Run a demo scan to preview the flow',
        'Or add ingredients by hand',
      ],
      primaryLabel: 'Add ingredients manually',
    ),
  };

  void _showTips(BuildContext context) {
    Haptics.light();
    showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.fromLTRB(
          24,
          20,
          24,
          24 + MediaQuery.viewInsetsOf(sheetContext).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Get a better scan', style: context.serif(22)),
            const SizedBox(height: 18),
            _tipRow(
              context,
              Icons.wb_twilight_outlined,
              'Good light beats a close-up — open the fridge door wide.',
            ),
            _tipRow(
              context,
              Icons.center_focus_strong_outlined,
              'Fill the frame, but keep items a hand’s width apart.',
            ),
            _tipRow(
              context,
              Icons.burst_mode_outlined,
              'Add more photos for pantry, freezer and cupboards.',
            ),
            const SizedBox(height: 12),
            PrimaryButton(
              label: 'Got it',
              onTap: () => Navigator.of(sheetContext).pop(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tipRow(BuildContext context, IconData icon, String text) {
    final c = context.c;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: c.oliveSoft,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, size: 19, color: c.olive),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              text,
              style: context.ui(14.5, color: c.inkSecondary, height: 1.45),
            ),
          ),
        ],
      ),
    );
  }
}

class _GlassIconButton extends StatelessWidget {
  const _GlassIconButton({
    required this.icon,
    required this.onTap,
    this.tooltip,
  });

  final IconData icon;
  final VoidCallback onTap;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final button = Semantics(
      button: true,
      label: tooltip,
      child: PressScale(
        onTap: onTap,
        child: Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(
            color: const Color(0xFF1B1712).withValues(alpha: 0.55),
            shape: BoxShape.circle,
            border: Border.all(
              color: const Color(0xFFFFFBF4).withValues(alpha: 0.16),
            ),
          ),
          child: Icon(icon, size: 22, color: const Color(0xFFFFFBF4)),
        ),
      ),
    );
    if (tooltip == null) return button;
    return Tooltip(message: tooltip!, child: button);
  }
}

class _ShutterButton extends StatelessWidget {
  const _ShutterButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    return Semantics(
      button: true,
      label: 'Take photo',
      child: PressScale(
        onTap: onPressed,
        scale: 0.9,
        child: Container(
          width: 78,
          height: 78,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: const Color(0xFFFFFBF4), width: 4),
          ),
          alignment: Alignment.center,
          child: Container(
            width: 60,
            height: 60,
            decoration: BoxDecoration(
              color: const Color(0xFFFFFBF4),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.camera_alt_rounded,
              size: 28,
              color: c.primaryDeep,
            ),
          ),
        ),
      ),
    );
  }
}

class _ViewfinderOverlay extends StatelessWidget {
  const _ViewfinderOverlay();

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(child: CustomPaint(painter: _BracketPainter()));
  }
}

class _BracketPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final side = w * 0.72;
    final box = Rect.fromCenter(
      center: Offset(w / 2, h * 0.46),
      width: side,
      height: side,
    );
    final paint = Paint()
      ..color = const Color(0xFFFFFBF4).withValues(alpha: 0.92)
      ..strokeWidth = 3.5
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    const len = 34.0;
    final l = box.left;
    final t = box.top;
    final b = box.bottom;
    final r = box.right;
    canvas.drawPath(
      Path()
        ..moveTo(l, t + len)
        ..lineTo(l, t)
        ..lineTo(l + len, t),
      paint,
    );
    canvas.drawPath(
      Path()
        ..moveTo(r - len, t)
        ..lineTo(r, t)
        ..lineTo(r, t + len),
      paint,
    );
    canvas.drawPath(
      Path()
        ..moveTo(l, b - len)
        ..lineTo(l, b)
        ..lineTo(l + len, b),
      paint,
    );
    canvas.drawPath(
      Path()
        ..moveTo(r - len, b)
        ..lineTo(r, b)
        ..lineTo(r, b - len),
      paint,
    );
    canvas.drawOval(
      box.deflate(box.width * 0.18),
      paint
        ..color = const Color(0xFFFFFBF4).withValues(alpha: 0.35)
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(_BracketPainter oldDelegate) => false;
}

class _FallbackView extends StatelessWidget {
  const _FallbackView({
    required this.initializing,
    required this.onDemo,
    required this.onPick,
  });

  final bool initializing;
  final VoidCallback onDemo;
  final VoidCallback onPick;

  @override
  Widget build(BuildContext context) {
    if (initializing) {
      return Container(
        color: const Color(0xFF141210),
        alignment: Alignment.center,
        child: const SizedBox(
          width: 30,
          height: 30,
          child: CircularProgressIndicator(
            strokeWidth: 2.6,
            color: Color(0xFFFFFBF4),
          ),
        ),
      );
    }
    return Container(
      color: const Color(0xFF141210),
      child: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 340),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 72,
                    height: 72,
                    decoration: BoxDecoration(
                      color: const Color(0xFF2A2620),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.videocam_off_outlined,
                      size: 30,
                      color: Color(0xFFFFFBF4),
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    'Camera unavailable',
                    textAlign: TextAlign.center,
                    style: context.serif(22, color: const Color(0xFFFFFBF4)),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'No live camera here. Pick photos from your library or run a demo scan.',
                    textAlign: TextAlign.center,
                    style: context.ui(
                      14.5,
                      color: const Color(0xFFFFFBF4).withValues(alpha: 0.7),
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 24),
                  PrimaryButton(label: 'Run a demo scan', onTap: onDemo),
                  const SizedBox(height: 10),
                  TextButton.icon(
                    onPressed: onPick,
                    icon: Icon(
                      Icons.photo_library_outlined,
                      size: 19,
                      color: const Color(0xFFFFFBF4).withValues(alpha: 0.8),
                    ),
                    label: Text(
                      'Choose photos instead',
                      style: context.ui(
                        15,
                        weight: FontWeight.w600,
                        color: const Color(0xFFFFFBF4).withValues(alpha: 0.8),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AnalyzingOverlay extends StatefulWidget {
  const _AnalyzingOverlay();

  @override
  State<_AnalyzingOverlay> createState() => _AnalyzingOverlayState();
}

class _AnalyzingOverlayState extends State<_AnalyzingOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _sweep = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  )..repeat(reverse: true);

  int _statusIndex = 0;
  Timer? _timer;

  static const _messages = [
    'Scanning photo…',
    'Analyzing ingredients…',
    'Detecting food items…',
    'Checking confidence…',
  ];

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(milliseconds: 750), (_) {
      if (!mounted) return;
      setState(() {
        _statusIndex = (_statusIndex + 1) % _messages.length;
      });
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _sweep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    return Container(
      color: const Color(0xFF141210).withValues(alpha: 0.94),
      child: SafeArea(
        child: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 230,
                height: 230,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(28),
                  color: const Color(0xFF221F19),
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    const DishArtwork(seed: 'scanning-frame', radius: 0),
                    AnimatedBuilder(
                      animation: _sweep,
                      builder: (context, _) => Align(
                        alignment: Alignment(0, -1 + 2 * _sweep.value),
                        child: Container(
                          height: 3,
                          margin: const EdgeInsets.symmetric(horizontal: 26),
                          decoration: BoxDecoration(
                            color: c.primary,
                            boxShadow: [
                              BoxShadow(
                                color: c.primary.withValues(alpha: 0.55),
                                blurRadius: 16,
                                spreadRadius: 3,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 36),
              SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(
                  strokeWidth: 2.4,
                  color: c.primary,
                ),
              ),
              const SizedBox(height: 20),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 240),
                child: Text(
                  _messages[_statusIndex],
                  key: ValueKey<int>(_statusIndex),
                  style: context.ui(
                    16,
                    weight: FontWeight.w600,
                    color: const Color(0xFFFFFBF4),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'You can add more photos afterwards',
                style: context.ui(
                  13,
                  color: const Color(0xFFFFFBF4).withValues(alpha: 0.55),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A short confirmation shown only once detection actually returned
/// ingredients, so "Ingredients found." is never claimed by a scan that is
/// still running or that found nothing.
class _FoundOverlay extends StatelessWidget {
  const _FoundOverlay({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    final label = count == 1 ? '1 ingredient' : '$count ingredients';
    return Container(
      color: const Color(0xFF141210).withValues(alpha: 0.94),
      child: SafeArea(
        child: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 84,
                height: 84,
                decoration: BoxDecoration(
                  color: c.olive.withValues(alpha: 0.18),
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.check_rounded, size: 42, color: c.olive),
              ),
              const SizedBox(height: 24),
              Text(
                'Ingredients found.',
                style: context.ui(
                  18,
                  weight: FontWeight.w700,
                  color: const Color(0xFFFFFBF4),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '$label detected — opening your results…',
                style: context.ui(
                  13.5,
                  color: const Color(0xFFFFFBF4).withValues(alpha: 0.7),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Copy for the scan recovery overlay, keyed by the real failure cause.
class _ScanRecovery {
  const _ScanRecovery({
    required this.icon,
    required this.title,
    required this.hints,
    required this.primaryLabel,
  });

  final IconData icon;
  final String title;
  final List<String> hints;
  final String primaryLabel;
}

class _ScanProblemOverlay extends StatelessWidget {
  const _ScanProblemOverlay({
    required this.icon,
    required this.title,
    required this.message,
    required this.primaryLabel,
    required this.onPrimary,
    required this.onClose,
    this.hints = const [],
  });

  final IconData icon;
  final String title;
  final String message;
  final String primaryLabel;
  final VoidCallback onPrimary;
  final VoidCallback onClose;
  final List<String> hints;

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    return Container(
      color: const Color(0xFF141210).withValues(alpha: 0.96),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 360,
              minHeight: MediaQuery.sizeOf(context).height - 48,
            ),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 76,
                    height: 76,
                    decoration: BoxDecoration(
                      color: c.error.withValues(alpha: 0.16),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(icon, size: 32, color: c.error),
                  ),
                  const SizedBox(height: 20),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: context.serif(23, color: const Color(0xFFFFFBF4)),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    message,
                    textAlign: TextAlign.center,
                    style: context.ui(
                      14.5,
                      color: const Color(0xFFFFFBF4).withValues(alpha: 0.72),
                      height: 1.5,
                    ),
                  ),
                  if (hints.isNotEmpty) ...[
                    const SizedBox(height: 18),
                    for (final hint in hints)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(
                          children: [
                            Icon(
                              Icons.check_circle_outline_rounded,
                              size: 16,
                              color: c.primary,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                hint,
                                style: context.ui(
                                  13.5,
                                  color: const Color(
                                    0xFFFFFBF4,
                                  ).withValues(alpha: 0.82),
                                  height: 1.4,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                  const SizedBox(height: 22),
                  PrimaryButton(label: primaryLabel, onTap: onPrimary),
                  const SizedBox(height: 6),
                  TextButton(
                    onPressed: onClose,
                    child: Text(
                      'Not now',
                      style: context.ui(
                        15,
                        weight: FontWeight.w600,
                        color: const Color(0xFFFFFBF4).withValues(alpha: 0.7),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
