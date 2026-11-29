import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:trading_mt5/core/core_storage.dart';
import 'package:trading_mt5/data/identity/higher_timeframe_reference_store.dart';
import 'package:trading_mt5/data/models/trade_direction.dart';

void main() {
  late Directory dir;
  late HigherTimeframeReferenceStore store;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('tmt5_boref_test');
    store = HigherTimeframeReferenceStore(CoreStorage.forRoot(dir.path));
  });

  tearDown(() => dir.deleteSync(recursive: true));

  HigherTimeframeReference ref(int closed, TradeDirection direction) =>
      HigherTimeframeReference(
        symbol: 'BTCUSDT',
        resolution: 'D',
        anchorBarTime: 1000,
        direction: direction,
        closedBarTime: closed,
        rev: 1,
      );

  test('wire format is SYMBOL|RESOLUTION|anchor|direction|closedBar|rev', () {
    expect(
      ref(2000, TradeDirection.long).wire,
      'BTCUSDT|D|1000|LONG|2000|1',
    );
    expect(
      ref(2000, TradeDirection.short).wire,
      'BTCUSDT|D|1000|SHORT|2000|1',
    );
  });

  test('a newer TradingView closed bar refreshes and increments rev', () {
    expect(store.recordIfNewer(ref(2000, TradeDirection.long)), isTrue);
    expect(store.recordIfNewer(ref(3000, TradeDirection.long)), isTrue);
    final stored = store.peek('BTCUSDT', 'D');
    expect(stored?.closedBarTime, 3000);
    expect(stored?.rev, 2);
    expect(stored?.wire, 'BTCUSDT|D|1000|LONG|3000|2');
  });

  test('same or older bar keeps the last-good snapshot unchanged', () {
    store.recordIfNewer(ref(3000, TradeDirection.short));
    expect(store.recordIfNewer(ref(3000, TradeDirection.long)), isFalse);
    expect(store.recordIfNewer(ref(2000, TradeDirection.long)), isFalse);
    final stored = store.peek('BTCUSDT', 'D');
    expect(stored?.direction, TradeDirection.short);
    expect(stored?.closedBarTime, 3000);
    expect(stored?.rev, 1);
  });

  test('snapshots survive a restart (new store instance)', () {
    store.recordIfNewer(ref(4000, TradeDirection.long));
    final reopened = HigherTimeframeReferenceStore(CoreStorage.forRoot(dir.path));
    expect(reopened.peek('BTCUSDT', 'D')?.wire, 'BTCUSDT|D|1000|LONG|4000|1');
    expect(reopened.peek('ETHUSDT', 'D'), isNull);
    expect(reopened.peek('BTCUSDT', 'W'), isNull);
  });
}
