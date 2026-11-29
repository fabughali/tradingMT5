import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:trading_mt5/core/core_storage.dart';
import 'package:trading_mt5/data/engine/worm10_decision.dart';
import 'package:trading_mt5/data/identity/entry_signal_store.dart';
import 'package:trading_mt5/data/identity/trade_signal_trace_store.dart';
import 'package:trading_mt5/data/identity/worm10_entry_signal_store.dart';
import 'package:trading_mt5/data/models/auto_category.dart';
import 'package:trading_mt5/data/models/bot_history_entry.dart';
import 'package:trading_mt5/data/models/signal.dart';
import 'package:trading_mt5/data/models/trade_direction.dart';

void main() {
  test('entry vote score survives worm10 snapshot JSON + update', () {
    final original = Worm10EntrySignalSnapshot(
      kind: Worm10EventKind.buyOpen1,
      barTime: 111,
      entryVoteScore: 100,
    );
    final back = Worm10EntrySignalSnapshot.fromJson(original.toJson());
    expect(back.entryVoteScore, 100);
    expect(back.withUpdate(Worm10EventKind.zigzagBuy, 222).entryVoteScore, 100);
  });

  test('legacy worm10 snapshot has no score and can adopt one', () {
    final legacy = Worm10EntrySignalSnapshot.fromJson({
      'kind': 'BUY_OPEN1',
      'bar_time': 111,
    });
    expect(legacy.entryVoteScore, isNull);
    expect(legacy.withEntryVoteScore(70).entryVoteScore, 70);
  });

  test('regular entry snapshot keeps its score through JSON', () {
    final original = EntrySignalSnapshot(
      tag: 'BUY_OPEN1',
      barTime: 333,
      entryVoteScore: 70,
    );
    final back = EntrySignalSnapshot.fromJson(original.toJson());
    expect(back.entryVoteScore, 70);
    expect(back.withUpdate('ZIGZAG_BUY', 444).entryVoteScore, 70);
  });

  test('pending late-fill intent carries the score through JSON + one-shot', () {
    final dir = Directory.systemTemp.createTempSync('tmt5_entryvote_test');
    try {
      final store = TradeSignalTraceStore(CoreStorage.forRoot(dir.path));
      store.rememberIntent(
        '1h|BTCUSDT',
        PendingOpenIntent(
          signal: 'BUY_OPEN1',
          barTime: 555,
          worm10: true,
          placedAt: DateTime.utc(2026, 11, 30),
          entryVoteScore: 100,
        ),
      );
      final reopened = TradeSignalTraceStore(CoreStorage.forRoot(dir.path));
      final intent = reopened.takeIntent('1h|BTCUSDT');
      expect(intent?.entryVoteScore, 100);
      expect(reopened.takeIntent('1h|BTCUSDT'), isNull);
    } finally {
      dir.deleteSync(recursive: true);
    }
  });

  test('bot history keeps entry_vote_score through JSON', () {
    final entry = BotHistoryEntry(
      id: 'x',
      ts: DateTime.utc(2026, 11, 30),
      mt5Symbol: 'BTCUSD.lv',
      tradingViewSymbol: 'BTCUSDT',
      category: AutoCategory.oneHour,
      ticket: 1,
      direction: TradeDirection.long,
      entryPrice: 1,
      startTime: DateTime.utc(2026, 11, 30),
      entryVoteScore: 100,
      stopReason: 'opposite_signal',
    );
    final back = BotHistoryEntry.fromJson(entry.toJson());
    expect(back.entryVoteScore, 100);
    expect(back.stopReason, 'opposite_signal');
  });

  test('Signal tags used by the sequential reader still parse', () {
    final s = Signal.fromJson({'time': 1, 'tag': 'BUY'});
    expect(s.tag, SignalTag.buy);
  });
}
