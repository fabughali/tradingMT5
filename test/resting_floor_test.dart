import 'package:flutter_test/flutter_test.dart';
import 'package:trading_mt5/data/risk/risk_gate.dart';

void main() {
  // Live 2026-11-28 17:5xZ: equity 14.12, margin 2.05, open exposure 7.05
  // (GALA + AVAX). A resting TRX buy-stop of 100 x 0.30019 = 30.02 would take
  // margin below the 150% floor if it filled, so it is cancelled; a small
  // order (ATOM-sized, ~2.0) is not.
  test('a resting order that would breach the floor on its own is over it', () {
    final trx = RiskGate.projectedMarginLevel(equity: 14.12, margin: 2.05, exposureNotional: 7.05, newNotional: 30.02)!;
    expect(trx, lessThanOrEqualTo(RiskGate.marginGateThresholdPct));
    final small = RiskGate.projectedMarginLevel(equity: 14.12, margin: 2.05, exposureNotional: 7.05, newNotional: 2.0)!;
    expect(small, greaterThan(RiskGate.marginGateThresholdPct));
  });
}
