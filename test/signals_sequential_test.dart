import 'package:flutter_test/flutter_test.dart';
import 'package:trading_mt5/data/models/signal.dart';
import 'package:trading_mt5/data/tradingview/signals_reader.dart';

void main() {
  SequentialScriptSnapshot spy(int bar, {List<RsiZoneSample>? zones}) =>
      SequentialScriptSnapshot(
        barTime: bar,
        rsiZones: zones ?? const [],
      );

  SequentialScriptSnapshot worm(
    int bar, {
    List<Signal>? zigzag,
    List<Signal>? supertrend,
  }) =>
      SequentialScriptSnapshot(
        barTime: bar,
        zigzagSignals: zigzag ?? const [],
        supertrendSignals: supertrend ?? const [],
      );

  test('spy and worm merge only on the same TradingView bar', () {
    final merged = mergeSequentialWorm10Snapshots(
      symbol: 'BTCUSDT',
      spy: spy(
        200,
        zones: const [
          RsiZoneSample(zone: RsiZone.green, time: 100),
          RsiZoneSample(zone: RsiZone.yellow, time: 200),
          RsiZoneSample(zone: RsiZone.blue, time: 300),
        ],
      ),
      worm: worm(
        200,
        zigzag: const [Signal(tag: SignalTag.buy, time: 150)],
        supertrend: const [Signal(tag: SignalTag.sell, time: 200)],
      ),
    );
    expect(merged.error, isNull);
    expect(merged.check?.latestBarTime, 200);
    expect(merged.check?.zigzag.signals.single.time, 150);
    expect(merged.check?.supertrend.signals.single.tag, SignalTag.sell);
    expect(
      merged.check?.rsiZones.map((z) => z.time).toList(),
      [100, 200],
    );
  });

  test('different bar times are a hard failure, never a mixed vote', () {
    final merged = mergeSequentialWorm10Snapshots(
      symbol: 'BTCUSDT',
      spy: spy(200),
      worm: worm(300),
    );
    expect(merged.check, isNull);
    expect(merged.error, 'bar-time mismatch: spy@200 worm@300');
  });

  test('a failed sequential read is never treated as an actionable check', () {
    const failed = Worm10ReadResult(error: 'bar-time mismatch', reReadAfterPopup: true);
    expect(failed.ok, isFalse);
    expect(failed.error, 'bar-time mismatch');
    expect(failed.reReadAfterPopup, isTrue);
  });

  test('an unpopulated script is a not-ready check, not a hard failure', () {
    final merged = mergeSequentialWorm10Snapshots(
      symbol: 'BTCUSDT',
      spy: spy(
        200,
        zones: const [RsiZoneSample(zone: RsiZone.green, time: 200)],
      ),
      worm: worm(0),
    );
    expect(merged.error, isNull);
    expect(merged.check?.latestBarTime, isNull);
    expect(merged.check?.zigzag.signals, isEmpty);
    expect(merged.check?.supertrend.signals, isEmpty);
    expect(merged.check?.rsiZones, isEmpty);
    expect(Worm10ReadResult(check: merged.check).ok, isTrue);

    final spyEmpty = mergeSequentialWorm10Snapshots(
      symbol: 'BTCUSDT',
      spy: spy(0),
      worm: worm(200, zigzag: const [Signal(tag: SignalTag.buy, time: 150)]),
    );
    expect(spyEmpty.error, isNull);
    expect(spyEmpty.check?.latestBarTime, isNull);
    expect(spyEmpty.check?.zigzag.signals, isEmpty);
  });
}
