import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/theme_extensions.dart';
import '../../core/utils/haptics.dart';
import '../../core/widgets/chips.dart';
import '../../state/domain_providers.dart';

/// A private, per-user list of finished scans. This is the only place old
/// scans live — the homepage only ever reflects the latest scan.
class ScanHistoryScreen extends ConsumerWidget {
  const ScanHistoryScreen({super.key});

  String _when(DateTime at) {
    const months = [
      'January',
      'February',
      'March',
      'April',
      'May',
      'June',
      'July',
      'August',
      'September',
      'October',
      'November',
      'December',
    ];
    final local = at.toLocal();
    final h = local.hour.toString().padLeft(2, '0');
    final m = local.minute.toString().padLeft(2, '0');
    return '${local.day} ${months[local.month - 1]} ${local.year} · $h:$m';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.c;
    final history = ref.watch(scanHistoryProvider);

    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: EdgeInsets.only(bottom: 40),
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(context.hPad, 6, context.hPad, 0),
              child: Row(
                children: [
                  IconButton(
                    onPressed: () => context.pop(),
                    icon: const Icon(Icons.arrow_back_rounded),
                  ),
                  const SizedBox(width: 2),
                  Expanded(
                    child: Text(
                      'Scan history',
                      style: context.serif(22),
                    ),
                  ),
                  if (history.isNotEmpty)
                    IconButton(
                      onPressed: () {
                        Haptics.light();
                        ref.read(scanHistoryProvider.notifier).clear();
                      },
                      tooltip: 'Clear history',
                      icon: Icon(
                        Icons.delete_outline_rounded,
                        size: 20,
                        color: c.inkTertiary,
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(context.hPad, 2, context.hPad, 0),
              child: Text(
                'Everything you scanned, newest first. '
                'New scans never bring old results to your home.',
                style: context.ui(13.5, color: c.inkSecondary, height: 1.4),
              ),
            ),
            const SizedBox(height: 10),
            if (history.isEmpty)
              Padding(
                padding: EdgeInsets.symmetric(horizontal: context.hPad),
                child: Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: c.surface,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: c.hairline),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.qr_code_scanner_rounded, color: c.olive),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'No scans yet — take a photo of your fridge to '
                          'start your history.',
                          style: context.ui(13.5, color: c.inkTertiary),
                        ),
                      ),
                    ],
                  ),
                ),
              )
            else
              for (var i = 0; i < history.length; i++) ...[
                if (i > 0) const SizedBox(height: 10),
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: context.hPad),
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: c.surface,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: c.hairline),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.image_search_rounded,
                                size: 17, color: c.inkTertiary),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _when(history[i].at),
                                style: context.ui(
                                  13,
                                  weight: FontWeight.w700,
                                  color: c.inkSecondary,
                                ),
                              ),
                            ),
                            if (history[i].imageCount > 0)
                              Text(
                                '${history[i].imageCount} '
                                '${history[i].imageCount == 1 ? 'photo' : 'photos'}',
                                style: context.ui(
                                  12,
                                  color: c.inkTertiary,
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final name in history[i].ingredients)
                              AppChip(label: name, dense: true, onTap: () {
                                Haptics.light();
                                context.push(
                                  '/search?q=${Uri.encodeComponent(name)}',
                                );
                              }),
                          ],
                        ),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton.icon(
                            onPressed: () {
                              Haptics.light();
                              ref
                                  .read(scanHistoryProvider.notifier)
                                  .remove(history[i].id);
                            },
                            style: TextButton.styleFrom(
                              foregroundColor: c.error,
                              visualDensity: VisualDensity.compact,
                            ),
                            icon: const Icon(Icons.delete_outline_rounded,
                                size: 16),
                            label: const Text('Remove'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
          ],
        ),
      ),
    );
  }
}