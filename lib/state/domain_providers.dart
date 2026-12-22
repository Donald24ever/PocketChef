import 'dart:async';
import 'dart:math';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/config/app_config.dart';
import '../core/firebase/firebase_bootstrap.dart';
import '../core/net/connectivity.dart';
import '../core/utils/pipeline_log.dart';
import '../data/models/plan_preferences.dart';
import '../data/models/recipe.dart';
import '../data/models/scan.dart';
import '../data/models/shopping_item.dart';
import '../data/models/user.dart';
import '../data/repositories/recipe_repository.dart';
import '../data/services/ai_service.dart';
import '../data/services/auto_plan_service.dart';
import '../data/services/cloud_store.dart';
import '../data/services/food_image_service.dart';
import '../data/services/gemini_ai_service.dart';
import '../data/services/gemini_service.dart';
import '../data/services/local_store.dart';
import 'app_state_provider.dart';
import 'cloud_providers.dart';

export 'auth_providers.dart';

/// UID of the active account (`''` for guests). Every per-user document is
/// namespaced under this value, so switching accounts reloads that user's
/// planner, shopping list, favourites and generated recipes.
final userScopeProvider = Provider<String>(
  (ref) =>
      ref.watch(appStateProvider.select((s) => s.value?.profile.uid ?? '')),
);

/// Writes one user's data to disk (SharedPreferences) and mirrors it to
/// Firestore. Every write is best-effort: local storage is the source of
/// truth and the network never blocks the UI.
class UserPersistence {
  UserPersistence(this._ref);

  final Ref _ref;

  String get _uid {
    try {
      return _ref.read(userScopeProvider);
    } catch (_) {
      return 'guest';
    }
  }

  /// Runs [action] off the UI stack and swallows any failure — persistence
  /// must never crash the app or block a tap.
  void _guard(Future<void> Function() action) {
    unawaited(() async {
      try {
        await action();
      } catch (error) {
        if (kDebugMode) debugPrint('Persistence skipped: $error');
      }
    }());
  }

  void favorites(Set<String> recipeIds, List<RecipeCollection> collections) {
    // Resolve everything that touches [ref] synchronously. The write itself
    // outlives the tap and may finish after this provider has been disposed
    // (a test container, a hot restart or a route change), and a disposed Ref
    // must never be read from an async continuation.
    final uid = _uid;
    final cloud = _ref.read(cloudStoreProvider);
    _guard(() async {
      await LocalStore.instance.writeJson(uid, 'favorites', {
        'recipeIds': recipeIds.toList(growable: false),
        'collections': collections
            .map((c) => c.toJson())
            .toList(growable: false),
      });
      await cloud.saveFavorites(recipeIds);
      await cloud.saveCollections(collections);
    });
  }

  void planner(List<PlannedMeal> meals) {
    final uid = _uid;
    final cloud = _ref.read(cloudStoreProvider);
    _guard(() async {
      await LocalStore.instance.writeJson(
        uid,
        'planner',
        meals.map((m) => m.toJson()).toList(growable: false),
      );
      await cloud.savePlanner(meals);
    });
  }

  void shopping(List<ShoppingItem> items) {
    final uid = _uid;
    final cloud = _ref.read(cloudStoreProvider);
    _guard(() async {
      await LocalStore.instance.writeJson(
        uid,
        'shopping',
        items.map((i) => i.toJson()).toList(growable: false),
      );
      await cloud.saveShopping(items);
    });
  }

  void pantry(List<PantryItem> items) {
    final uid = _uid;
    final cloud = _ref.read(cloudStoreProvider);
    _guard(() async {
      await LocalStore.instance.writeJson(
        uid,
        'pantry',
        items.map((i) => i.toJson()).toList(growable: false),
      );
      await cloud.savePantry(items);
    });
  }

  void scanHistory(List<ScanRecord> records) {
    final uid = _uid;
    final cloud = _ref.read(cloudStoreProvider);
    _guard(() async {
      await LocalStore.instance.writeJson(
        uid,
        'scanHistory',
        records.map((r) => r.toJson()).toList(growable: false),
      );
      await cloud.saveScanHistory(records);
    });
  }

  void generatedRecipes(List<Recipe> recipes) {
    final uid = _uid;
    final cloud = _ref.read(cloudStoreProvider);
    _guard(() async {
      await LocalStore.instance.writeJson(
        uid,
        'generatedRecipes',
        recipes.map((r) => r.toJson()).toList(growable: false),
      );
      await cloud.saveGeneratedRecipes(recipes);
    });
  }
}

final userPersistenceProvider = Provider<UserPersistence>(
  (ref) => UserPersistence(ref),
);

/// Builds weekly plans: Gemini when a key is configured, the local ranking
/// engine otherwise (and whenever an AI answer fails validation).
final autoPlanServiceProvider = Provider<AutoPlanService>(
  (ref) => AutoPlanService(gemini: GeminiService(idToken: _geminiIdToken)),
);

/// Looks up real food photography for recipes without a baked-in image.
final foodImageServiceProvider = Provider<FoodImageService>(
  (ref) => FoodImageService(),
);

/// Uses Gemini for on-device ingredient detection when an API key was supplied
/// via `--dart-define`; otherwise the bundled demo pipeline.
final aiServiceProvider = Provider<AiService>(
  (ref) => AppConfig.hasGeminiBackend
      ? GeminiAiService(client: GeminiService(idToken: _geminiIdToken))
      : DemoAiService(),
);

/// Firebase ID token for proxy-authenticated Gemini calls. Null on the direct
/// (baked-key) path or when Firebase is not configured.
Future<String?> _geminiIdToken() async {
  if (!FirebaseBootstrap.isReady) return null;
  return FirebaseAuth.instance.currentUser?.getIdToken();
}

class PantryNotifier extends Notifier<List<PantryItem>> {
  @override
  List<PantryItem> build() => const [];

  void addFromDetected(List<DetectedIngredient> detected) {
    final next = [...state];
    for (final item in detected) {
      final key = item.name.toLowerCase();
      final index = next.indexWhere((e) => e.name.toLowerCase() == key);
      if (index >= 0) {
        final existing = next[index];
        next[index] = PantryItem(
          name: existing.name,
          addedAt: DateTime.now(),
          timesSeen: existing.timesSeen + 1,
        );
      } else {
        next.insert(0, PantryItem(name: item.name, addedAt: DateTime.now()));
      }
    }
    state = next;
    _persist();
  }

  void remove(String name) {
    state = state
        .where((e) => e.name.toLowerCase() != name.toLowerCase())
        .toList(growable: false);
    _persist();
  }

  void clear() {
    state = const [];
    _persist();
  }

  /// Replaces the pantry when another account's data is loaded (or cleared).
  void hydrate(List<PantryItem> items) => state = items;

  void _persist() => ref.read(userPersistenceProvider).pantry(state);

  Set<String> get names => state.map((e) => e.name.toLowerCase()).toSet();
}

final pantryProvider = NotifierProvider<PantryNotifier, List<PantryItem>>(
  PantryNotifier.new,
);

class FavoritesState {
  const FavoritesState({
    this.recipeIds = const {},
    this.collections = const [],
  });

  final Set<String> recipeIds;
  final List<RecipeCollection> collections;

  FavoritesState copyWith({
    Set<String>? recipeIds,
    List<RecipeCollection>? collections,
  }) {
    return FavoritesState(
      recipeIds: recipeIds ?? this.recipeIds,
      collections: collections ?? this.collections,
    );
  }
}

class FavoritesNotifier extends Notifier<FavoritesState> {
  @override
  FavoritesState build() => const FavoritesState();

  void toggle(String recipeId) {
    final ids = {...state.recipeIds};
    if (!ids.remove(recipeId)) ids.add(recipeId);
    state = state.copyWith(recipeIds: ids);
    _persist();
  }

  bool isSaved(String recipeId) => state.recipeIds.contains(recipeId);

  void createCollection(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    state = state.copyWith(
      collections: [
        ...state.collections,
        RecipeCollection(
          id: 'c${DateTime.now().microsecondsSinceEpoch}',
          name: trimmed,
          recipeIds: const [],
        ),
      ],
    );
    _persist();
  }

  void toggleInCollection(String collectionId, String recipeId) {
    state = state.copyWith(
      collections: state.collections
          .map((c) {
            if (c.id != collectionId) return c;
            final ids = [...c.recipeIds];
            if (!ids.remove(recipeId)) ids.add(recipeId);
            return RecipeCollection(id: c.id, name: c.name, recipeIds: ids);
          })
          .toList(growable: false),
    );
    _persist();
  }

  void deleteCollection(String collectionId) {
    state = state.copyWith(
      collections: state.collections
          .where((c) => c.id != collectionId)
          .toList(growable: false),
    );
    _persist();
  }

  /// Replaces favourites when another account's data is loaded (or cleared).
  void hydrate(Set<String> recipeIds, List<RecipeCollection> collections) =>
      state = FavoritesState(recipeIds: recipeIds, collections: collections);

  void _persist() => ref
      .read(userPersistenceProvider)
      .favorites(state.recipeIds, state.collections);
}

final favoritesProvider = NotifierProvider<FavoritesNotifier, FavoritesState>(
  FavoritesNotifier.new,
);

class ScanNotifier extends Notifier<ScanSession> {
  @override
  ScanSession build() => const ScanSession();

  /// Supersedes any in-flight analysis when photos change or a scan is reset,
  /// so a slow earlier request cannot overwrite the newer session.
  int _analysisGeneration = 0;

  /// Begins a brand-new scan session.
  ///
  /// Wipes everything derived from the previous scan — the scanned results,
  /// the pantry (which [PantryNotifier.addFromDetected] feeds with each
  /// "Find recipes"), the freshly-scanned celebration and the ingredient
  /// checklists seeded from the old pantry — so the homepage only ever shows
  /// the latest scan and its calculations are never contaminated by old data.
  void freshStart() {
    _analysisGeneration++;
    state = const ScanSession();
    ref.read(recentScanProvider.notifier).clear();
    ref.read(pantryProvider.notifier).clear();
    ref.read(ingredientChecklistProvider.notifier).clearAll();
  }

  void reset() {
    _analysisGeneration++;
    state = const ScanSession();
  }

  /// Adds a batch of photos and analyses the whole set once.
  ///
  /// The old per-photo loop in the UI re-analysed every photo already in the
  /// session, so picking N photos cost N remote passes (and N proxy rate-limit
  /// tokens) instead of one.
  Future<void> addAndAnalyzeMany(List<ScanImage> images) async {
    if (images.isEmpty) return;
    final generation = ++_analysisGeneration;
    state = state.copyWith(
      images: [...state.images, ...images],
      phase: ScanPhase.analyzing,
      clearError: true,
    );
    await _analyze(generation);
  }

  Future<void> addAndAnalyze(ScanImage image) => addAndAnalyzeMany([image]);

  Future<void> analyzeExistingImages() async {
    final generation = ++_analysisGeneration;
    state = state.copyWith(phase: ScanPhase.analyzing, clearError: true);
    await _analyze(generation);
  }

  Future<void> _analyze(int generation) async {
    try {
      final result = await ref
          .read(aiServiceProvider)
          .detectIngredients(state.images);
      if (generation != _analysisGeneration) return;

      // The photo itself was rejected before any model saw its pixels.
      final rejection = result.rejection;
      if (rejection != null) {
        state = state.copyWith(
          phase: ScanPhase.failed,
          issue: rejection,
          error: rejection.failureMessage,
          clearLowConfidence: true,
        );
        return;
      }

      if (result.unavailable) {
        state = state.copyWith(
          phase: ScanPhase.failed,
          issue: ScanIssue.detectionUnavailable,
          error: ScanIssue.detectionUnavailable.failureMessage,
          clearLowConfidence: true,
        );
        return;
      }

      if (result.hasQualityProblem) {
        state = state.copyWith(
          phase: ScanPhase.failed,
          issue: ScanIssue.lowImageQuality,
          error: ScanIssue.lowImageQuality.failureMessage,
          clearLowConfidence: true,
        );
        return;
      }

      if (result.ingredients.isEmpty) {
        final low = result.lowConfidence
            .map((d) => d.name)
            .toList(growable: false);
        state = state.copyWith(
          phase: ScanPhase.failed,
          issue: ScanIssue.noFoodIngredients,
          error: low.isEmpty ? ScanIssue.noFoodIngredients.failureMessage : 'We could not confirm any of the ingredients. Move closer and try again.',
          lowConfidence: low,
        );
        return;
      }

      state = state.copyWith(
        detected: result.ingredients,
        phase: ScanPhase.ready,
        issue: ScanIssue.none,
        lowConfidence: result.lowConfidence
            .map((d) => d.name)
            .toList(growable: false),
        clearError: true,
      );
      ref
          .read(recentScanProvider.notifier)
          .announce(
            result.ingredients.map((d) => d.name).toList(growable: false),
          );
      ref
          .read(scanHistoryProvider.notifier)
          .record(result.ingredients, imageCount: state.images.length);
    } on GeminiException catch (error, stack) {
      // The vision API failed for a known, classifiable reason. Pick the
      // honest issue and show its message — never raw server text.
      final issue = await _issueForGeminiFailure(error.kind, error, stack);
      if (generation != _analysisGeneration) return;
      state = state.copyWith(
        phase: ScanPhase.failed,
        issue: issue,
        error: issue.failureMessage,
        clearLowConfidence: true,
      );
    } catch (error, stack) {
      if (generation != _analysisGeneration) return;
      // Truly unexpected. Log it for diagnosis but never blame the network —
      // the user did nothing wrong.
      PipelineLog.failure('scan.analyze', error, stack: stack, reported: true);
      state = state.copyWith(
        phase: ScanPhase.failed,
        issue: ScanIssue.none,
        error: ScanIssue.none.failureMessage,
        clearLowConfidence: true,
      );
    }
  }

  /// Classifies a [GeminiFailureKind] into the [ScanIssue] the cook should see.
  /// A transport failure is only reported as "no internet" when the probe
  /// actually finds no connection; otherwise it is the service at fault.
  Future<ScanIssue> _issueForGeminiFailure(
    GeminiFailureKind kind,
    GeminiException error,
    StackTrace? stack,
  ) async {
    PipelineLog.failure(
      'scan.api',
      error,
      stack: stack,
      fields: {'kind': kind.name},
      reported:
          kind == GeminiFailureKind.server ||
          kind == GeminiFailureKind.invalidResponse,
    );
    return switch (kind) {
      GeminiFailureKind.notConfigured ||
      GeminiFailureKind.auth => ScanIssue.authenticationFailed,
      GeminiFailureKind.rateLimited => ScanIssue.rateLimited,
      GeminiFailureKind.server => ScanIssue.apiUnavailable,
      GeminiFailureKind.network ||
      GeminiFailureKind.timeout => await _classifyTransportFailure(),
      GeminiFailureKind.badRequest => ScanIssue.photoInvalid,
      GeminiFailureKind.payloadTooLarge => ScanIssue.photoTooLarge,
      GeminiFailureKind.invalidResponse => ScanIssue.apiUnavailable,
    };
  }

  /// Decides whether a transport failure is really an offline problem or a
  /// service-side one. An interface check that itself fails is treated as
  /// "online" so we never manufacture an offline message from a broken probe.
  Future<ScanIssue> _classifyTransportFailure() async {
    try {
      final online = await const ConnectivityProbe().isOnline;
      return online ? ScanIssue.apiUnavailable : ScanIssue.networkUnavailable;
    } catch (_) {
      return ScanIssue.apiUnavailable;
    }
  }

  /// Ends the current scan because a real camera/photograph could not be
  /// produced or read — facts, not a network guess.
  void failScan(ScanIssue issue) {
    state = state.copyWith(
      phase: ScanPhase.failed,
      issue: issue,
      error: issue.failureMessage,
      clearLowConfidence: true,
    );
  }

  void addManual(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    final exists = state.detected.any(
      (d) => d.name.toLowerCase() == trimmed.toLowerCase(),
    );
    if (exists) return;
    state = state.copyWith(
      detected: [
        ...state.detected,
        DetectedIngredient(name: trimmed, confidence: 1, sourceSeed: -1),
      ],
      phase: ScanPhase.ready,
      clearError: true,
      clearLowConfidence: true,
    );
  }

  void removeDetected(String name) {
    state = state.copyWith(
      detected: state.detected
          .where((d) => d.name.toLowerCase() != name.toLowerCase())
          .toList(growable: false),
    );
  }

  void removeImage(int seed) {
    state = state.copyWith(
      images: state.images.where((i) => i.seed != seed).toList(growable: false),
      // Drop only the detections that came from this photo; manual ingredients
      // and detections from other photos stay attached to their own source.
      detected: state.detected
          .where((d) => d.sourceSeed != seed)
          .toList(growable: false),
    );
  }
}

final scanProvider = NotifierProvider<ScanNotifier, ScanSession>(
  ScanNotifier.new,
);

/// The outcome of the most recent successful scan, kept for the current
/// session only.
///
/// The home screen uses it to celebrate the detected ingredients and then
/// fade them away, so a scan never lingers on the home page forever.
/// [dismissed] flips once the chips have finished fading or the shopper has
/// moved on to the recipe suggestions.
class RecentScan {
  const RecentScan({required this.names, this.dismissed = false});

  final List<String> names;

  /// `true` once the chips are no longer welcome on the home screen.
  final bool dismissed;

  RecentScan copyWith({bool? dismissed}) =>
      RecentScan(names: names, dismissed: dismissed ?? this.dismissed);
}

class RecentScanNotifier extends Notifier<RecentScan?> {
  @override
  RecentScan? build() => null;

  /// A fresh detection replaces any previous celebration.
  void announce(List<String> names) {
    if (names.isEmpty) return;
    state = RecentScan(names: names);
  }

  /// Removes the chips from the home screen without forgetting the scan.
  void dismiss() {
    final current = state;
    if (current == null || current.dismissed) return;
    state = current.copyWith(dismissed: true);
  }

  /// Forgets the scan entirely (start of a brand new one).
  void clear() => state = null;
}

final recentScanProvider = NotifierProvider<RecentScanNotifier, RecentScan?>(
  RecentScanNotifier.new,
);

/// Per-recipe ingredient tick lists: what the shopper has confirmed they own
/// after buying. Seeded from the pantry the first time a recipe is opened and
/// then driven purely by the user, in the recipe screen as well as in cooking
/// mode.
class IngredientChecklistNotifier extends Notifier<Map<String, Set<String>>> {
  @override
  Map<String, Set<String>> build() => const {};

  /// Ingredients the cook deliberately unticked, even though they are in the
  /// pantry. Newly scanned pantry items must not silently re-tick them.
  final Map<String, Set<String>> _unticked = {};

  Set<String> checkedFor(String recipeId) =>
      state[recipeId] ?? const <String>{};

  /// Seeds pantry contents as ticked when a recipe is first opened, and adds
  /// newly scanned pantry items later without overriding deliberate unticks.
  void seed(String recipeId, Iterable<String> available) {
    final excluded = _unticked[recipeId] ?? const <String>{};
    final current = checkedFor(recipeId);
    final additions = available
        .map((name) => name.toLowerCase())
        .where((name) => !excluded.contains(name));
    final merged = {...current, ...additions};
    if (merged.length == current.length) return;
    state = {...state, recipeId: merged};
  }

  void toggle(String recipeId, String ingredient) {
    final key = ingredient.toLowerCase();
    final ticks = {...checkedFor(recipeId)};
    final unticked = {...(_unticked[recipeId] ?? const <String>{})};
    if (!ticks.remove(key)) {
      ticks.add(key);
      unticked.remove(key);
    } else {
      unticked.add(key);
    }
    _unticked[recipeId] = unticked;
    state = {...state, recipeId: ticks};
  }

  void clear(String recipeId) {
    if (!state.containsKey(recipeId)) return;
    state = {...state}..remove(recipeId);
    _unticked.remove(recipeId);
  }

  /// Forgets every tick list at once. Called when a brand new scan begins,
  /// because the lists were seeded from the previous scan's pantry and would
  /// otherwise report stale "missing" calculations for the new one.
  void clearAll() {
    _unticked.clear();
    state = const {};
  }
}

final ingredientChecklistProvider =
    NotifierProvider<IngredientChecklistNotifier, Map<String, Set<String>>>(
      IngredientChecklistNotifier.new,
    );

/// The ingredients a chef can already cook with, according to the checklist.
/// Pantry contents start ticked via [IngredientChecklistNotifier.seed], so the
/// ticks remain the single source of truth: unticking an ingredient immediately
/// makes it missing in the recipe detail, Start Cooking dialog and cooking mode.
Set<String> availableIngredients(Set<String> checked) => checked;

/// Finished scans (the ingredients we spotted) kept as a per-user history.
class ScanHistoryNotifier extends Notifier<List<ScanRecord>> {
  @override
  List<ScanRecord> build() => const [];

  void record(List<DetectedIngredient> detected, {int imageCount = 0}) {
    final entry = ScanRecord(
      id: 'sr${DateTime.now().microsecondsSinceEpoch}',
      at: DateTime.now(),
      ingredients: detected.map((d) => d.name).toList(growable: false),
      imageCount: imageCount,
    );
    state = [entry, ...state].take(25).toList(growable: false);
    ref.read(userPersistenceProvider).scanHistory(state);
  }

  void remove(String id) {
    state = state.where((r) => r.id != id).toList(growable: false);
    ref.read(userPersistenceProvider).scanHistory(state);
  }

  void clear() {
    state = const [];
    ref.read(userPersistenceProvider).scanHistory(state);
  }

  /// Replaces the history when another account's data is loaded (or cleared).
  void hydrate(List<ScanRecord> records) => state = records;
}

final scanHistoryProvider =
    NotifierProvider<ScanHistoryNotifier, List<ScanRecord>>(
      ScanHistoryNotifier.new,
    );

class ShoppingNotifier extends Notifier<List<ShoppingItem>> {
  @override
  List<ShoppingItem> build() => const [];

  String _aisleFor(String name, RecipeRepository repo) {
    for (final recipe in repo.all()) {
      for (final ingredient in recipe.ingredients) {
        if (ingredient.name.toLowerCase() == name.toLowerCase()) {
          return ingredient.aisle;
        }
      }
    }
    return Aisles.pantry;
  }

  void addMissing(List<String> names, {required String source}) {
    final repo = ref.read(recipeRepositoryProvider);
    final existing = state.map((e) => e.name.toLowerCase()).toSet();
    final additions = <ShoppingItem>[];
    for (final name in names) {
      if (existing.contains(name.toLowerCase())) continue;
      additions.add(
        ShoppingItem(
          id: 's${DateTime.now().microsecondsSinceEpoch}${additions.length}',
          name: name,
          aisle: _aisleFor(name, repo),
          source: source,
        ),
      );
    }
    if (additions.isNotEmpty) {
      state = [...state, ...additions];
      _persist();
    }
  }

  void addItem({required String name, String quantity = ''}) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    final repo = ref.read(recipeRepositoryProvider);
    state = [
      ...state,
      ShoppingItem(
        id: 's${DateTime.now().microsecondsSinceEpoch}',
        name: trimmed,
        aisle: _aisleFor(trimmed, repo),
        quantity: quantity.trim(),
        source: 'Added by you',
      ),
    ];
    _persist();
  }

  void toggle(String id) {
    state = state
        .map((e) => e.id == id ? e.copyWith(checked: !e.checked) : e)
        .toList(growable: false);
    _persist();
  }

  void remove(String id) {
    state = state.where((e) => e.id != id).toList(growable: false);
    _persist();
  }

  void clearChecked() {
    state = state.where((e) => !e.checked).toList(growable: false);
    _persist();
  }

  /// Replaces the list when another account's data is loaded (or cleared).
  void hydrate(List<ShoppingItem> items) => state = items;

  void _persist() => ref.read(userPersistenceProvider).shopping(state);
}

final shoppingProvider = NotifierProvider<ShoppingNotifier, List<ShoppingItem>>(
  ShoppingNotifier.new,
);

class PlannerNotifier extends Notifier<List<PlannedMeal>> {
  @override
  List<PlannedMeal> build() => const [];

  void assign({
    required int day,
    required String recipeId,
    required int servings,
    required MealType mealType,
  }) {
    final meal = PlannedMeal(
      id: 'p${DateTime.now().microsecondsSinceEpoch}',
      day: day,
      recipeId: recipeId,
      servings: servings,
      mealType: mealType,
    );
    state = [...state, meal];
    _sync();
  }

  void moveTo(String mealId, int day) {
    state = state
        .map(
          (m) => m.id == mealId
              ? PlannedMeal(
                  id: m.id,
                  day: day,
                  recipeId: m.recipeId,
                  servings: m.servings,
                  mealType: m.mealType,
                )
              : m,
        )
        .toList(growable: false);
    _sync();
  }

  void remove(String mealId) {
    state = state.where((m) => m.id != mealId).toList(growable: false);
    _sync();
  }

  void autoPlan({required List<String> recipeIds, required int servings}) {
    if (recipeIds.isEmpty) return;
    var cursor = state.length % recipeIds.length;
    final additions = <PlannedMeal>[];
    for (var day = 0; day < 7; day++) {
      if (state.any((m) => m.day == day)) continue;
      final id = recipeIds[cursor % recipeIds.length];
      cursor++;
      additions.add(
        PlannedMeal(
          id: 'p${DateTime.now().microsecondsSinceEpoch}$day',
          day: day,
          recipeId: id,
          servings: servings,
          mealType: MealType.dinner,
        ),
      );
    }
    state = [...state, ...additions];
    _sync();
  }

  /// Preference-aware auto plan. Fills every day that has no meals yet:
  /// Gemini invents the recipes when configured, otherwise the local engine
  /// ranks the catalog. Returns `null` when there is nothing left to fill.
  Future<AutoPlanResult?> autoPlanSmart({
    required PlanPreferences prefs,
    required List<Recipe> pool,
    String contextHint = '',
  }) async {
    final freeDays = [
      for (var day = 0; day < 7; day++)
        if (!state.any((m) => m.day == day)) day,
    ];
    if (freeDays.isEmpty) return null;

    final result = await ref
        .read(autoPlanServiceProvider)
        .generate(
          prefs: prefs,
          pool: pool,
          freeDays: freeDays,
          avoidRecipeIds: state.map((m) => m.recipeId).toSet(),
          contextHint: contextHint,
        );
    if (result.picks.isEmpty) return result;

    if (result.recipes.isNotEmpty) {
      ref.read(generatedRecipesProvider.notifier).addAll(result.recipes);
    }

    final epoch = DateTime.now().microsecondsSinceEpoch;
    final additions = <PlannedMeal>[];
    for (var i = 0; i < result.picks.length; i++) {
      final pick = result.picks[i];
      additions.add(
        PlannedMeal(
          id: 'p$epoch$i',
          day: pick.day,
          recipeId: pick.recipe.id,
          servings: prefs.people,
          mealType: pick.mealType,
        ),
      );
    }
    state = [...state, ...additions];
    _sync();
    return result;
  }

  void shuffleDays() {
    if (state.isEmpty) return;
    final meals = [...state]..shuffle(Random());
    state = [
      for (var i = 0; i < meals.length; i++)
        PlannedMeal(
          id: meals[i].id,
          day: i % 7,
          recipeId: meals[i].recipeId,
          servings: meals[i].servings,
          mealType: meals[i].mealType,
        ),
    ];
    _sync();
  }

  void clear() {
    state = const [];
    _sync();
  }

  void _sync() => ref.read(userPersistenceProvider).planner(state);

  /// Replaces the plan when another account's data is loaded (or cleared).
  void hydrate(List<PlannedMeal> meals) => state = meals;
}

final plannerProvider = NotifierProvider<PlannerNotifier, List<PlannedMeal>>(
  PlannerNotifier.new,
);

final plannerTrayProvider = Provider<List<Recipe>>((ref) {
  final favorites = ref.watch(favoritesProvider).recipeIds;
  final repo = ref.watch(recipeRepositoryProvider);
  final saved = repo.byIds(favorites);
  if (saved.length >= 5) return saved;
  final extra = repo
      .all()
      .where((r) => !favorites.contains(r.id))
      .take(8 - saved.length)
      .toList(growable: false);
  return [...saved, ...extra];
});

class ScanSuggestion {
  const ScanSuggestion({required this.matches, required this.ingredientCount});

  final List<RecipeMatch> matches;
  final int ingredientCount;
}

final scanSuggestionsProvider = FutureProvider.autoDispose<ScanSuggestion>((
  ref,
) async {
  final session = ref.watch(scanProvider);
  final profile = ref.watch(appStateProvider.select((s) => s.value?.profile));
  final ingredients = session.detected
      .map((d) => d.name)
      .toList(growable: false);
  if (ingredients.isEmpty) {
    return const ScanSuggestion(matches: [], ingredientCount: 0);
  }
  final diets = profile?.diets ?? const <DietTag>[];
  final allergies = profile?.allergies ?? const <String>[];
  final matches = await ref
      .read(aiServiceProvider)
      .suggestRecipes(
        ingredients: ingredients,
        diets: diets,
        allergies: allergies,
      );
  return ScanSuggestion(matches: matches, ingredientCount: ingredients.length);
});

/// Recipes produced by the AI meal planner. They behave exactly like catalog
/// recipes (open, cook, add to the plan) and persist per user so a plan
/// survives a restart even when the API key is absent next launch.
class GeneratedRecipesNotifier extends Notifier<List<Recipe>> {
  @override
  List<Recipe> build() => const [];

  void addAll(List<Recipe> recipes) {
    if (recipes.isEmpty) return;
    final known = state.map((r) => r.id).toSet();
    final added = recipes
        .where((r) => !known.contains(r.id))
        .toList(growable: false);
    if (added.isEmpty) return;
    state = [...added, ...state];
    _persist();
    _enrichMissing();
  }

  /// Looks up artwork for every recipe that still has none. Recipes restored
  /// from disk or Firestore arrive without an image and are only enriched on
  /// this path, so it runs after every load as well as after a fresh
  /// generation.
  void _enrichMissing() {
    for (final recipe in state) {
      if (recipe.imageUrl.isEmpty) unawaited(_enrichImage(recipe));
    }
  }

  /// Generated recipes start without artwork; look one up on TheMealDB and
  /// Wikimedia Commons and patch it in when a match exists.
  Future<void> _enrichImage(Recipe recipe) async {
    try {
      final url = await ref.read(foodImageServiceProvider).lookup(recipe.title);
      if (url == null) return;
      state = [
        for (final r in state)
          r.id == recipe.id && r.imageUrl.isEmpty
              ? r.copyWith(imageUrl: url)
              : r,
      ];
      _persist();
    } catch (_) {
      // Artwork is optional — the recipe stays usable without it.
    }
  }

  /// Replaces the list when another account's data is loaded (or cleared).
  void hydrate(List<Recipe> recipes) {
    state = recipes;
    _enrichMissing();
  }

  void _persist() => ref.read(userPersistenceProvider).generatedRecipes(state);
}

final generatedRecipesProvider =
    NotifierProvider<GeneratedRecipesNotifier, List<Recipe>>(
      GeneratedRecipesNotifier.new,
    );

/// The catalog plus anything the planner generated for the signed-in user.
final recipeRepositoryProvider = Provider<RecipeRepository>((ref) {
  final generated = ref.watch(generatedRecipesProvider);
  if (generated.isEmpty) return CatalogRecipeRepository();
  return ComposedRecipeRepository(
    base: CatalogRecipeRepository(),
    extra: generated,
  );
});

class ComposedRecipeRepository implements RecipeRepository {
  const ComposedRecipeRepository({required this.base, required this.extra});

  final RecipeRepository base;
  final List<Recipe> extra;

  List<Recipe> _all() => [...extra, ...base.all()];

  @override
  List<Recipe> all() => _all();

  @override
  Recipe? byId(String id) {
    for (final recipe in _all()) {
      if (recipe.id == id) return recipe;
    }
    return null;
  }

  @override
  List<Recipe> byIds(Iterable<String> ids) =>
      ids.map(byId).whereType<Recipe>().toList(growable: false);

  @override
  List<Recipe> quickPicks({int count = 6}) =>
      _all().take(count).toList(growable: false);
}

/// Loads the active account's documents (local first, Firestore read-back
/// when available) whenever the uid changes, and clears every notifier in
/// between so one account's data is never shown to another.
final userDataCoordinatorProvider = Provider<void>((ref) {
  String? lastUid;
  var generation = 0;

  void clearAll() {
    ref.read(favoritesProvider.notifier).hydrate(const {}, const []);
    ref.read(plannerProvider.notifier).hydrate(const []);
    ref.read(shoppingProvider.notifier).hydrate(const []);
    ref.read(pantryProvider.notifier).hydrate(const []);
    ref.read(scanHistoryProvider.notifier).hydrate(const []);
    ref.read(generatedRecipesProvider.notifier).hydrate(const []);
  }

  Future<void> hydrate(String uid) async {
    final token = ++generation;
    try {
      final local = await _readLocal(uid);
      final cloud = await _readCloud(ref.read(cloudStoreProvider));
      if (!ref.mounted || token != generation) return; // superseded
      ref
          .read(favoritesProvider.notifier)
          .hydrate(
            cloud?.favorites ?? local.favorites,
            cloud?.collections ?? local.collections,
          );
      ref
          .read(plannerProvider.notifier)
          .hydrate(cloud?.planner ?? local.planner);
      ref
          .read(shoppingProvider.notifier)
          .hydrate(cloud?.shopping ?? local.shopping);
      ref.read(pantryProvider.notifier).hydrate(cloud?.pantry ?? local.pantry);
      ref
          .read(scanHistoryProvider.notifier)
          .hydrate(cloud?.scanHistory ?? local.scanHistory);
      ref
          .read(generatedRecipesProvider.notifier)
          .hydrate(cloud?.generated ?? local.generated);

      final cloudProfile = cloud?.profile;
      if (cloudProfile != null) {
        await ref
            .read(appStateProvider.notifier)
            .applyCloudProfile(cloudProfile);
      }
    } catch (error) {
      if (kDebugMode) debugPrint('User data hydrate skipped: $error');
    }
  }

  ref.listen<AsyncValue<AppState>>(appStateProvider, (_, next) {
    if (!ref.mounted) return;
    final profile = next.value?.profile;
    if (profile == null) return; // still loading
    if (lastUid == profile.uid) return;
    lastUid = profile.uid;
    clearAll();
    unawaited(hydrate(profile.uid));
  }, fireImmediately: true);
});

class _LocalData {
  const _LocalData({
    required this.favorites,
    required this.collections,
    required this.planner,
    required this.shopping,
    required this.pantry,
    required this.scanHistory,
    required this.generated,
  });

  final Set<String> favorites;
  final List<RecipeCollection> collections;
  final List<PlannedMeal> planner;
  final List<ShoppingItem> shopping;
  final List<PantryItem> pantry;
  final List<ScanRecord> scanHistory;
  final List<Recipe> generated;
}

class _CloudData {
  const _CloudData({
    required this.profile,
    required this.favorites,
    required this.collections,
    required this.planner,
    required this.shopping,
    required this.pantry,
    required this.scanHistory,
    required this.generated,
  });

  final UserProfile? profile;
  final Set<String>? favorites;
  final List<RecipeCollection>? collections;
  final List<PlannedMeal>? planner;
  final List<ShoppingItem>? shopping;
  final List<PantryItem>? pantry;
  final List<ScanRecord>? scanHistory;
  final List<Recipe>? generated;
}

Future<_LocalData> _readLocal(String uid) async {
  final store = LocalStore.instance;
  final favorites = await store.readJson(uid, 'favorites');
  final planner = await store.readJson(uid, 'planner');
  final shopping = await store.readJson(uid, 'shopping');
  final pantry = await store.readJson(uid, 'pantry');
  final scanHistory = await store.readJson(uid, 'scanHistory');
  final generated = await store.readJson(uid, 'generatedRecipes');
  return _LocalData(
    favorites: _idSet(
      favorites is Map<String, Object?> ? favorites['recipeIds'] : null,
    ),
    collections: _fromJsonList(
      favorites is Map<String, Object?> ? favorites['collections'] : null,
      RecipeCollection.fromJson,
    ),
    planner: _fromJsonList(planner, PlannedMeal.fromJson),
    shopping: _fromJsonList(shopping, ShoppingItem.fromJson),
    pantry: _fromJsonList(pantry, PantryItem.fromJson),
    scanHistory: _fromJsonList(scanHistory, ScanRecord.fromJson),
    generated: _fromJsonList(generated, Recipe.fromJson),
  );
}

Future<_CloudData?> _readCloud(CloudStore store) async {
  try {
    final profile = store.loadProfile();
    final favorites = store.loadFavorites();
    final collections = store.loadCollections();
    final planner = store.loadPlanner();
    final shopping = store.loadShopping();
    final pantry = store.loadPantry();
    final scanHistory = store.loadScanHistory();
    final generated = store.loadGeneratedRecipes();
    return _CloudData(
      profile: await profile,
      favorites: await favorites,
      collections: await collections,
      planner: await planner,
      shopping: await shopping,
      pantry: await pantry,
      scanHistory: await scanHistory,
      generated: await generated,
    );
  } catch (_) {
    return null;
  }
}

Set<String> _idSet(Object? raw) => {
  for (final id in raw as List<Object?>? ?? const []) id.toString(),
};

List<T> _fromJsonList<T>(
  Object? raw,
  T Function(Map<String, Object?>) fromJson,
) {
  final items = <T>[];
  for (final entry in raw as List<Object?>? ?? const []) {
    if (entry is Map<String, Object?>) {
      try {
        items.add(fromJson(entry));
      } catch (_) {
        // Skip malformed entries instead of losing the whole document.
      }
    }
  }
  return items;
}
