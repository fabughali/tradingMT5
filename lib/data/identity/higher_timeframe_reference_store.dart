import '../../core/core_storage.dart';
import '../models/trade_direction.dart';

/// A persistent D/W "boRef" snapshot (2026-11-30, per the user's item 3):
/// `SYMBOL|RESOLUTION|anchorBarTime|direction|closedBarTime|rev`.
///
/// [closedBarTime] comes from TradingView's own loaded bar (the latest bar
/// minus one full period), never from a UTC wall-clock boundary. [rev] is
/// incremented only when a genuinely newer closed bar is recorded, so a failed
/// re-read simply leaves the last-good snapshot untouched.
class HigherTimeframeReference {
  const HigherTimeframeReference({
    required this.symbol,
    required this.resolution,
    required this.anchorBarTime,
    required this.direction,
    required this.closedBarTime,
    required this.rev,
  });

  final String symbol;
  final String resolution;
  final int anchorBarTime;
  final TradeDirection direction;
  final int closedBarTime;
  final int rev;

  String get directionWire =>
      direction == TradeDirection.long ? 'LONG' : 'SHORT';

  String get wire =>
      '${symbol.toUpperCase()}|$resolution|$anchorBarTime|$directionWire|$closedBarTime|$rev';

  Map<String, dynamic> toJson() => {
    'symbol': symbol.toUpperCase(),
    'resolution': resolution,
    'anchor_bar_time': anchorBarTime,
    'direction': directionWire,
    'closed_bar_time': closedBarTime,
    'rev': rev,
    'wire': wire,
  };

  factory HigherTimeframeReference.fromJson(Map<String, dynamic> json) {
    final directionWire = (json['direction'] as String?) ?? 'LONG';
    return HigherTimeframeReference(
      symbol: json['symbol'] as String,
      resolution: json['resolution'] as String,
      anchorBarTime: (json['anchor_bar_time'] as num).toInt(),
      direction: directionWire == 'SHORT'
          ? TradeDirection.short
          : TradeDirection.long,
      closedBarTime: (json['closed_bar_time'] as num).toInt(),
      rev: (json['rev'] as num).toInt(),
    );
  }
}

class HigherTimeframeReferenceStore {
  HigherTimeframeReferenceStore(this._storage) {
    load();
  }

  final CoreStorage _storage;
  final Map<String, HigherTimeframeReference> _byKey = {};

  static String key(String symbol, String resolution) =>
      '${symbol.toUpperCase()}|$resolution';

  void load() {
    final raw = _storage.readJsonObject(_storage.higherTimeframeReferenceFile) ?? const {};
    _byKey.clear();
    raw.forEach((key, value) {
      if (value is! Map<String, dynamic>) return;
      try {
        final ref = HigherTimeframeReference.fromJson(value);
        _byKey[key] = ref;
      } catch (_) {
        // Skip one corrupt snapshot rather than failing the whole load.
      }
    });
  }

  void _persist() => _storage.writeJson(
    _storage.higherTimeframeReferenceFile,
    _byKey.map((k, v) => MapEntry(k, v.toJson())),
  );

  HigherTimeframeReference? peek(String symbol, String resolution) =>
      _byKey[key(symbol, resolution)];

  /// Records [ref] only when its TradingView closed bar is newer than the
  /// stored one. Returns true when a new snapshot was actually written.
  bool recordIfNewer(HigherTimeframeReference ref) {
    final k = key(ref.symbol, ref.resolution);
    final existing = _byKey[k];
    if (existing != null && ref.closedBarTime <= existing.closedBarTime) {
      return false;
    }
    final next = HigherTimeframeReference(
      symbol: ref.symbol,
      resolution: ref.resolution,
      anchorBarTime: ref.anchorBarTime,
      direction: ref.direction,
      closedBarTime: ref.closedBarTime,
      rev: (existing?.rev ?? 0) + 1,
    );
    _byKey[k] = next;
    _persist();
    return true;
  }
}
