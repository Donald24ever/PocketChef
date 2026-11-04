import 'package:connectivity_plus/connectivity_plus.dart';

/// A thin, injectable wrapper around [Connectivity] so the vision pipeline can
/// fail fast when there is no interface at all.
///
/// A false result is always preferred over a true one here: the real network
/// call later decides. If the platform probe itself throws (e.g. in tests or
/// on an exotic device), we assume the interface is present rather than block
/// a scan behind a broken probe.
class ConnectivityProbe {
  const ConnectivityProbe([this._connectivity]);

  final Connectivity? _connectivity;

  Future<bool> get isOnline async {
    try {
      final result = await (_connectivity ?? Connectivity()).checkConnectivity();
      return result.any((r) => r != ConnectivityResult.none);
    } catch (_) {
      // Probe failure must never be mistaken for being offline.
      return true;
    }
  }
}