import 'package:flutter/foundation.dart';

import '../firebase/firebase_bootstrap.dart';

/// Structured logging for the scan pipeline.
///
/// Every stage of taking a photo → validating it → calling the vision API →
/// parsing the reply is logged under a consistent stage name with context
/// fields, so a failing scan can be traced end to end from the log (or from
/// Crashlytics when a failure is fatal enough to report).
///
/// Never log secrets: API keys, auth tokens or raw user data are not accepted
/// here. Image bytes are only ever logged as their length, never their content.
class PipelineLog {
  const PipelineLog._();

  /// Sanitises a short label for use as a logging stage name.
  static String _sanitize(String value) {
    final clean = value.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return clean.isEmpty ? 'unknown' : clean;
  }

  /// Logs a normal pipeline milestone (capture, save, upload, response, parse).
  static void step(
    String stage,
    String message, [
    Map<String, Object?> fields = const {},
  ]) {
    final entry = StringBuffer('[$_prefix] ');
    entry
      ..write(_sanitize(stage))
      ..write(' ')
      ..write(message);
    for (final entryField in fields.entries) {
      entry
        ..write(' | ')
        ..write(entryField.key)
        ..write('=')
        ..write(entryField.value);
    }
    // Always emitted in debug; surfaced to Crashlytics only for failures via
    // [failure], so a healthy scan never inflates the error roster.
    if (kDebugMode) debugPrint(entry.toString());
  }

  /// Logs a pipeline failure and reports it to telemetry. [error] is never the
  /// raw server payload — the caller passes a safe description.
  ///
  /// [reported] when true also routes the failure to Crashlytics so field
  /// diagnostics see it; the message itself carries no user data.
  static void failure(
    String stage,
    Object error, {
    StackTrace? stack,
    Map<String, Object?> fields = const {},
    bool reported = false,
  }) {
    final safeError = _safeErrorText(error);
    final entry = StringBuffer('[$_prefix] FAIL ');
    entry
      ..write(_sanitize(stage))
      ..write(' ')
      ..write(safeError);
    for (final entryField in fields.entries) {
      entry
        ..write(' | ')
        ..write(entryField.key)
        ..write('=')
        ..write(entryField.value);
    }
    if (kDebugMode) debugPrint(entry.toString());
    if (reported) FirebaseBootstrap.reportError(safeError, stack);
  }

  /// Converts an exception into a bounded, redacted description. Raw exceptions
  /// can contain local file paths or header values, which must never reach
  /// debug logs or Crashlytics.
  static String _safeErrorText(Object error) {
    var text = error.toString();
    text = text.replaceAll(
      RegExp(r'(bearer\s+)[A-Za-z0-9._-]+', caseSensitive: false),
      r'$1<redacted>',
    );
    text = text.replaceAll(
      RegExp(
        r'(x-goog-api-key\s*[:=]\s*)[A-Za-z0-9._-]+',
        caseSensitive: false,
      ),
      r'$1<redacted>',
    );
    text = text.replaceAll(
      RegExp(r'(/Users/|/var/folders/|/data/user/|C:\\Users\\)[^\s,;}\]]+'),
      '<path>',
    );
    if (text.length > 300) text = '${text.substring(0, 300)}…';
    return text;
  }

  static const String _prefix = 'scan-pipeline';
}
