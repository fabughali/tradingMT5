import 'package:flutter_test/flutter_test.dart';
import 'package:trading_mt5/data/engine/auto_volume.dart';

AutoCandidate cand(
  String key, {
  double priority = 0,
  double weight = 1,
  double perLot = 0.7,
  double min = 1,
  double max = 0,
}) =>
    AutoCandidate(
      key: key,
      priority: priority,
      weight: weight,
      perLot: perLot,
      volumeMin: min,
      volumeMax: max,
      volumeStep: 1,
    );

void main() {
  group('autoPairWeights (dollars, 30 days)', () {
    test('top third x2, middle x1, bottom x0.5, losers x0.5, thin history x1', () {
      final w = autoPairWeights({
        'A': const PairHistory(pnl: 10, trades: 10),
        'B': const PairHistory(pnl: 5, trades: 10),
        'C': const PairHistory(pnl: 3, trades: 10),
        'D': const PairHistory(pnl: 2, trades: 10),
        'E': const PairHistory(pnl: 1, trades: 10),
        'F': const PairHistory(pnl: -4, trades: 10),
        'G': const PairHistory(pnl: 50, trades: 2),
      });
      expect(w['A'], 2.0);
      expect(w['B'], 2.0);
      expect(w['C'], 1.0);
      expect(w['D'], 1.0);
      expect(w['E'], 0.5);
      expect(w['F'], 0.5);
      expect(w['G'], 1.0, reason: 'fewer than 5 trades = neutral');
    });

    test('a loser in the top third is still x0.5', () {
      final w = autoPairWeights({
        'A': const PairHistory(pnl: -1, trades: 9),
        'B': const PairHistory(pnl: -2, trades: 9),
        'C': const PairHistory(pnl: -3, trades: 9),
      });
      expect(w.values.toSet(), {0.5});
    });
  });

  group('allocateAutoVolumes (2026-12-01 priority allocator)', () {
    test('one pair gets at most 65% of the 85% pool', () {
      // room 100 -> pool 85 -> per-pair cap 65% = 55.25 -> 55.25/0.7 = 78.9 -> 78
      final r = allocateAutoVolumes(room: 100, freeSlots: 5, candidates: [cand('A')]);
      expect(r['A']!.fits, isTrue);
      expect(r['A']!.volume, 78);
      // Post margin: 100 + 78*0.7 = 154.6 -> 300/154.6 = 194% > the 150% floor.
      expect(300 / (100 + 78 * 0.7) * 100, greaterThan(150));
    });

    test('pairs share the pool equally', () {
      // pool 85, 2 pairs -> 42.5 each -> 42.5/0.7 = 60.7 -> 60
      final r = allocateAutoVolumes(room: 100, freeSlots: 5, candidates: [cand('A'), cand('B')]);
      expect(r['A']!.volume, 60);
      expect(r['B']!.volume, 60);
    });

    test('best 30-day pairs get the 5 slots, the rest wait', () {
      final r = allocateAutoVolumes(room: 100, freeSlots: 5, candidates: [
        cand('A', priority: 10),
        cand('B', priority: 9),
        cand('C', priority: 8),
        cand('D', priority: 7),
        cand('E', priority: 6),
        cand('F', priority: -5),
      ]);
      for (final k in ['A', 'B', 'C', 'D', 'E']) {
        expect(r[k]!.fits, isTrue, reason: k);
        expect(r[k]!.volume, 24); // pool 85 / 5 = 17 -> 24.2 -> 24
      }
      expect(r['F']!.fits, isFalse);
      expect(r['F']!.volume, 1);
    });

    test('no slot free -> everything waits (max 5 concurrent)', () {
      final r = allocateAutoVolumes(room: 100, freeSlots: 0, candidates: [cand('A'), cand('B')]);
      expect(r['A']!.fits, isFalse);
      expect(r['B']!.fits, isFalse);
      expect(r['A']!.why, contains('5 auto trades'));
    });

    test('a pair whose share is below the broker minimum is dropped and the rest re-split', () {
      // pool 85, 3 pairs -> 28.3 share; C needs 45*0.7 = $31.5 -> 45 lots.
      final r = allocateAutoVolumes(room: 100, freeSlots: 5, candidates: [
        cand('A', priority: 3),
        cand('B', priority: 2),
        cand('C', priority: 1, perLot: 0.7, min: 45),
      ]);
      // k=3 fails (C's share 28.3 < 45); k=2 -> share 42.5 -> 60 lots each.
      expect(r['A']!.volume, 60);
      expect(r['B']!.volume, 60);
      expect(r['C']!.fits, isFalse);
      expect(r['C']!.volume, 45);
    });

    test('priority decides who is dropped when the room covers fewer pairs', () {
      // Top pair needs 70 lots: at k=2 the share ($42.5 -> 60.7 lots) is too
      // small, at k=1 ($55.25 -> 78.9 lots) it fits. The lower pair is left
      // out rather than replacing the best pair.
      final r = allocateAutoVolumes(room: 100, freeSlots: 5, candidates: [
        cand('A', priority: 5, min: 70),
        cand('B', priority: 1, min: 70),
      ]);
      expect(r['A']!.fits, isTrue);
      expect(r['A']!.volume, 78);
      expect(r['B']!.fits, isFalse);
    });

    test('capped at volume_max', () {
      final r = allocateAutoVolumes(room: 100, freeSlots: 5, candidates: [cand('A', max: 20)]);
      expect(r['A']!.volume, 20);
    });

    test('no room above the soft floor -> volumeMin and fits=false', () {
      final r = allocateAutoVolumes(room: 0, freeSlots: 5, candidates: [cand('A')]);
      expect(r['A']!.fits, isFalse);
      expect(r['A']!.volume, 1);
      expect(r['A']!.why, contains('soft floor'));
    });
  });

  test('autoRoom sizes from the 155% soft floor, not the 150% hard floor', () {
    // equity 300, margin 100 (300% margin level): room above 155% = 300/1.55 - 100.
    final soft = autoRoom(
      equity: 300,
      margin: 100,
      exposureNotional: 2000,
      restingNotional: 0,
      reservedMargin: 0,
      safety: 1,
    );
    expect(soft, closeTo(300 / 1.55 - 100, 1e-9));
    final hard = autoRoom(
      equity: 300,
      margin: 100,
      exposureNotional: 2000,
      restingNotional: 0,
      reservedMargin: 0,
      softFloorPct: 150,
      safety: 1,
    );
    expect(soft, lessThan(hard));
  });

  test('reserveForFixed keeps room only for fixed pairs that fit, smallest first', () {
    // room 100, rate 0.1: needs 300 (30$), 500 (50$), 5000 (500$ - ETH-like).
    final r = reserveForFixed(room: 100, rate: 0.1, needs: const [
      FixedNeed('eth', 5000),
      FixedNeed('b', 500),
      FixedNeed('a', 300),
    ]);
    expect(r, closeTo(80, 1e-9));
  });
}
