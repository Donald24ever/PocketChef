import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Namespaced, per-account persistence on top of SharedPreferences.
///
/// Every key is prefixed with the signed-in uid (`guest` for the offline
/// demo session) so two accounts on the same device never read each other's
/// planner, shopping list or favourites.
class LocalStore {
  const LocalStore();

  static const LocalStore instance = LocalStore();

  /// Document names that belong to a user scope, used by [clear].
  static const List<String> userDocuments = [
    'profile',
    'favorites',
    'planner',
    'shopping',
    'pantry',
    'scanHistory',
    'generatedRecipes',
  ];

  static String namespace(String uid) =>
      uid.trim().isEmpty ? 'guest' : uid.trim();

  String keyFor(String uid, String document) => 'u.${namespace(uid)}.$document';

  Future<void> writeJson(String uid, String document, Object? value) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString(keyFor(uid, document), jsonEncode(value ?? const {}));
  }

  Future<Object?> readJson(String uid, String document) async {
    final sp = await SharedPreferences.getInstance();
    final raw = sp.getString(keyFor(uid, document));
    if (raw == null || raw.isEmpty) return null;
    try {
      return jsonDecode(raw);
    } catch (_) {
      return null;
    }
  }

  Future<void> remove(String uid, String document) async {
    final sp = await SharedPreferences.getInstance();
    await sp.remove(keyFor(uid, document));
  }

  /// Drops every document belonging to [uid] (used when a session ends).
  Future<void> clear(String uid) async {
    final sp = await SharedPreferences.getInstance();
    for (final document in userDocuments) {
      await sp.remove(keyFor(uid, document));
    }
  }

  /// Carries a guest's saved data into a newly signed-in account.
  ///
  /// The guest profile itself is deliberately skipped: the authenticated
  /// profile comes from the identity provider. Existing account documents are
  /// never overwritten, so returning users keep their own saves.
  Future<void> migrateGuestData(String toUid) async {
    const from = 'guest';
    final target = namespace(toUid);
    if (target == from) return;

    final sp = await SharedPreferences.getInstance();
    for (final document in userDocuments) {
      if (document == 'profile') continue;
      final source = keyFor(from, document);
      final destination = keyFor(toUid, document);
      if (sp.containsKey(destination)) continue;
      final value = sp.getString(source);
      if (value != null && value.isNotEmpty) {
        await sp.setString(destination, value);
      }
    }
  }
}
