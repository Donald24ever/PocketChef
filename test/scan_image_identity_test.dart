import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pocketchef_ai/data/models/scan.dart';
import 'package:pocketchef_ai/state/domain_providers.dart';

void main() {
  test(
    'real photo ids are unique, monotonic and never demo/manual sentinels',
    () {
      final ids = List.generate(64, (_) => ScanImageId.next());

      expect(ids.toSet().length, ids.length);
      for (var i = 1; i < ids.length; i++) {
        expect(ids[i], greaterThan(ids[i - 1]));
      }
      for (final id in ids) {
        expect(id, isNot(-1));
        expect(id, isNot(inInclusiveRange(0, 9)));
        expect(id, isNot(42));
      }
    },
  );

  test('removing a photo only removes that photo and its detections', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(scanProvider.notifier);

    final first = ScanImage(
      bytes: Uint8List.fromList(const [1, 2, 3]),
      seed: ScanImageId.next(),
      label: 'Camera',
    );
    final second = ScanImage(
      bytes: Uint8List.fromList(const [4, 5, 6]),
      seed: ScanImageId.next(),
      label: 'Library',
    );
    notifier.state = ScanSession(
      images: [first, second],
      detected: [
        DetectedIngredient(
          name: 'Eggs',
          confidence: 0.95,
          sourceSeed: first.seed,
        ),
        DetectedIngredient(
          name: 'Onion',
          confidence: 0.94,
          sourceSeed: second.seed,
        ),
      ],
      phase: ScanPhase.ready,
    );

    notifier.removeImage(first.seed);

    expect(notifier.state.images.map((i) => i.seed), [second.seed]);
    // Overlay matching and source mapping rely on sourceSeed == image.seed;
    // removing one photo must not make the other photo's boxes disappear or
    // attach to the wrong frame.
    expect(
      notifier.state.detected
          .where((d) => d.sourceSeed == second.seed)
          .map((d) => d.name),
      ['Onion'],
    );
    expect(
      notifier.state.detected
          .where((d) => d.sourceSeed == first.seed)
          .map((d) => d.name),
      isEmpty,
    );
  });
}
