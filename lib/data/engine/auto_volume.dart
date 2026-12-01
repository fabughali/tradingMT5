import 'dart:math';

import 'volume_step.dart';

/// Auto volume (2026-11-05, v1.6.65, per the user: "if volume set to (auto)
/// then app decide what volume is good for achieving max gain and not
/// reaching margin less than 150" / "max number of trades ... max gain ...
/// watch history and understand what pairs has best gain and then apply max
/// volume" / "dollars are more important to me than percentage").
///
/// 2026-12-01, v1.6.89 - priority allocation (the approved update): the
/// margin room is no longer shared proportionally. The best pairs (30-day
/// dollar result) get the open slots first, the room left is split evenly
/// between the pairs that can actually afford the broker minimum, and the
/// whole pool is capped well above the 150% hard floor.
///
/// Pure helpers only - the engine supplies the live account and history.

/// One pair's 30-day closed result, in dollars (profit + swaps + commission).
class PairHistory {
  const PairHistory({required this.pnl, required this.trades});
  final double pnl;
  final int trades;
}

/// Fewer closed trades than this in 30 days = not enough history: weight 1.
const autoMinHistoryTrades = 5;

/// Weight per pair from its 30-day DOLLAR result (the user's choice, not
/// per-unit-of-size). Pairs with [autoMinHistoryTrades]+ trades are ranked by
/// dollars: top third x2, middle third x1, bottom third x0.5 - and any pair
/// that lost (or made nothing) is x0.5 whatever its rank. Pairs with too few
/// trades, or no history at all, are x1. Keys are returned upper-cased.
Map<String, double> autoPairWeights(Map<String, PairHistory> history) {
  final ranked = history.entries.where((e) => e.value.trades >= autoMinHistoryTrades).toList()
    ..sort((a, b) => b.value.pnl.compareTo(a.value.pnl));
  final weights = <String, double>{};
  for (final e in history.entries) {
    weights[e.key.toUpperCase()] = 1.0;
  }
  final n = ranked.length;
  for (var i = 0; i < n; i++) {
    final e = ranked[i];
    double w;
    if (e.value.pnl <= 0) {
      w = 0.5;
    } else if (i < (n / 3).ceil()) {
      w = 2.0;
    } else if (i < (2 * n / 3).ceil()) {
      w = 1.0;
    } else {
      w = 0.5;
    }
    weights[e.key.toUpperCase()] = w;
  }
  return weights;
}

/// Same margin rate [RiskGate.projectedMarginLevel] assumes for a new trade.
double autoMarginRate({required double margin, required double exposureNotional, double minRate = 0.07}) =>
    exposureNotional > 0 && margin > 0 ? max(margin / exposureNotional, minRate) : minRate;

// ---------------------------------------------------------------------------
// Approved allocation limits (2026-12-01)
// ---------------------------------------------------------------------------

/// At most this many AUTO pairs may be open or resting at once. Further
/// auto pairs wait even if margin would allow them.
const int autoMaxConcurrent = 5;

/// Room above the soft floor that the auto pairs may use together. The
/// remaining 15% is the buffer that keeps the account clear of the floor.
const double autoPoolCap = 0.85;

/// No single pair may take more than this share of the auto pool, so one
/// high-priority pair can never eat the whole allowance on its own.
const double autoPerPairCap = 0.65;

/// Soft target band. Allocation is sized from the room above 155% (the
/// lower edge of 155-160%), while [RiskGate.marginGateThresholdPct] (150%)
/// stays the hard floor every order still has to pass.
const double autoSoftFloorPct = 155;

/// Haircut so a size computed to land exactly on a limit still passes the
/// strictly-above checks downstream.
const double autoSafety = 0.99;

/// Margin room above [softFloorPct] after the resting orders' margin and the
/// margin set aside for waiting fixed pairs.
double autoRoom({
  required double equity,
  required double margin,
  required double exposureNotional,
  required double restingNotional,
  required double reservedMargin,
  double softFloorPct = autoSoftFloorPct,
  double safety = autoSafety,
}) {
  final rate = autoMarginRate(margin: margin, exposureNotional: exposureNotional);
  return (equity / (softFloorPct / 100) - margin - restingNotional * rate - reservedMargin) * safety;
}

/// A fixed-volume pair that is waiting to open: its card volume's notional.
class FixedNeed {
  const FixedNeed(this.key, this.notional);
  final String key;
  final double notional;
}

/// Margin dollars set aside for waiting FIXED pairs (per the user: "there
/// could be cases ... auto volume trades and fixed volume trades"). Only a
/// fixed pair that could really open is reserved - smallest first, while it
/// still fits in [room] - so one that can never fit (ETH at 0.6 on this
/// account) does not starve every auto pair.
double reserveForFixed({required double room, required double rate, required List<FixedNeed> needs}) {
  final sorted = [...needs]..sort((a, b) => a.notional.compareTo(b.notional));
  var reserved = 0.0;
  for (final n in sorted) {
    final m = n.notional * rate;
    if (reserved + m > room) break;
    reserved += m;
  }
  return reserved;
}

/// Result of the allocator: the size to send, and a short why for logs/GUI.
class AutoVolume {
  const AutoVolume(this.volume, this.why, {required this.fits});
  final double volume;
  final String why;

  /// False when the pair must wait: not in the top slots, no room above the
  /// soft floor, or its share cannot reach [volumeMin].
  final bool fits;
}

/// One auto pair waiting to open, as the allocator sees it.
class AutoCandidate {
  const AutoCandidate({
    required this.key,
    required this.priority,
    required this.weight,
    required this.perLot,
    required this.volumeMin,
    required this.volumeMax,
    required this.volumeStep,
  });

  /// Identity used in the returned map (the MT5 symbol, upper-cased).
  final String key;

  /// Ranking value: the pair's 30-day dollar result. Larger is better.
  final double priority;

  /// The 30-day weight (2/1/0.5) - tie-break only, and shown in logs.
  final double weight;

  /// Margin dollars one whole lot needs right now.
  final double perLot;

  final double volumeMin;
  final double volumeMax;
  final double volumeStep;
}

/// Priority allocator (2026-12-01). Returns a size for every candidate that
/// got a slot; the rest come back `fits: false` with the reason.
///
/// 1. Order by 30-day dollars ([AutoCandidate.priority]) - best first,
///    [AutoCandidate.weight] then key as deterministic tie-breaks.
/// 2. At most [freeSlots] pairs can open ([autoMaxConcurrent] minus the AUTO
///    pairs already open/resting). Pairs below the cut wait.
/// 3. Pool = [room] x [autoPoolCap] (the 15% buffer stays unused).
/// 4. Take the largest prefix of the ordered pairs that can ALL afford an
///    equal share of the pool, each share capped at [autoPerPairCap] of the
///    pool. Priority decides who is included; equal shares maximise how many
///    of them actually open.
/// 5. Volume = share / [AutoCandidate.perLot], snapped DOWN to the broker
///    grid and capped at volumeMax. A pair whose share cannot reach
///    volumeMin is left out and the share is re-split among the rest.
Map<String, AutoVolume> allocateAutoVolumes({
  required double room,
  required int freeSlots,
  required List<AutoCandidate> candidates,
  double poolCap = autoPoolCap,
  double perPairCap = autoPerPairCap,
}) {
  final out = <String, AutoVolume>{};
  String f(double v) => v.toStringAsFixed(2);
  if (candidates.isEmpty) return out;

  final ordered = [...candidates]..sort((a, b) {
      final p = b.priority.compareTo(a.priority);
      if (p != 0) return p;
      final w = b.weight.compareTo(a.weight);
      if (w != 0) return w;
      return a.key.compareTo(b.key);
    });

  final slots = freeSlots < 0 ? 0 : min(freeSlots, ordered.length);
  final pool = max(0.0, room) * poolCap;
  var chosen = <AutoCandidate>[];

  if (slots > 0 && pool > 0) {
    // Largest prefix that everyone in it can afford at an equal share.
    for (var k = slots; k >= 1; k--) {
      final prefix = ordered.take(k).toList();
      final share = min(pool / k, pool * perPairCap);
      final allFit = prefix.every((c) {
        if (c.perLot <= 0) return false;
        final raw = share / c.perLot;
        final capped = c.volumeMax > 0 ? min(raw, c.volumeMax) : raw;
        return capped + 1e-9 >= c.volumeMin;
      });
      if (allFit) {
        chosen = prefix;
        break;
      }
    }
  }

  if (chosen.isEmpty) {
    for (final c in ordered) {
      final why = slots <= 0
          ? 'waiting: $autoMaxConcurrent auto trades already open/resting'
          : pool <= 0
              ? 'no margin room above the ${autoSoftFloorPct.toStringAsFixed(0)}% soft floor'
              : 'waiting: its share cannot reach the broker minimum';
      out[c.key] = AutoVolume(c.volumeMin, why, fits: false);
    }
    return out;
  }

  final share = min(pool / chosen.length, pool * perPairCap);
  for (final c in chosen) {
    final raw = share / c.perLot;
    var volume = snapVolumeToStep(raw, volumeMin: c.volumeMin, volumeStep: c.volumeStep);
    if (c.volumeMax > 0 && volume > c.volumeMax) {
      volume = snapVolumeToStep(c.volumeMax, volumeMin: c.volumeMin, volumeStep: c.volumeStep);
    }
    out[c.key] = AutoVolume(
      volume,
      'top ${chosen.length} of ${ordered.length} by 30d \$${f(c.priority)}: '
          'share \$${f(share)} of pool \$${f(pool)} (x${c.weight.toStringAsFixed(1)})',
      fits: true,
    );
  }
  for (final c in ordered.skip(chosen.length)) {
    out[c.key] = AutoVolume(
      c.volumeMin,
      'waiting: lower 30-day priority than the ${chosen.length} pair(s) the room covers',
      fits: false,
    );
  }
  return out;
}
