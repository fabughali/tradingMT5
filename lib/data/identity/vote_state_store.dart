import '../../core/core_storage.dart';

/// Latest 1H/1D/1W vote record per symbol (2026-12-01).
///
/// The engine writes this on every vote evaluation so the GUI can show a
/// stable per-timeframe record on cards even when no waitingReason is set.
/// D/W boRef wires come from [HigherTimeframeReferenceStore] snapshots;
/// 1H is the live decision timeframe and has no boRef.
class VoteStateStore {
  VoteStateStore(this._storage);

  final CoreStorage _storage;

  Map<String, Map<String, dynamic>> _readRaw() {
    final raw = _storage.readJsonObject(_storage.voteStateFile) ?? const {};
    return raw.map((k, v) => MapEntry(k.toUpperCase(), (v as Map<String, dynamic>)));
  }

  void _write(Map<String, Map<String, dynamic>> map) =>
      _storage.writeJson(_storage.voteStateFile, map);

  void record(String tvSymbol, Map<String, dynamic> state) {
    final map = _readRaw();
    map[tvSymbol.toUpperCase()] = {
      ...state,
      'at': DateTime.now().toIso8601String(),
    };
    _write(map);
  }

  Map<String, dynamic>? peek(String tvSymbol) =>
      _readRaw()[tvSymbol.toUpperCase()];

  void clear(String tvSymbol) {
    final map = _readRaw();
    if (map.remove(tvSymbol.toUpperCase()) != null) _write(map);
  }
}
