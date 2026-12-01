import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:trading_mt5/core/core_storage.dart';
import 'package:trading_mt5/data/identity/vote_state_store.dart';

void main() {
  test('records and reads latest vote state per symbol', () {
    final dir = Directory.systemTemp.createTempSync('tmt5_vote_state_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    final storage = CoreStorage.forRoot(dir.path);
    final store = VoteStateStore(storage);

    store.record('BTCUSDT', {
      'h1': 'LONG',
      'd1': 'SHORT',
      'w1': 'LONG',
      'score': 70,
      'threshold': 50,
      'blocked': false,
      'act': 'LONG',
      'text': '1H LONG / 1D SHORT / 1W LONG = 70% LONG -> act LONG',
      'boRefD': 'BTCUSDT|D|1|LONG|2|1',
      'boRefW': 'BTCUSDT|W|3|LONG|4|1',
    });

    final got = store.peek('btcusdt');
    expect(got, isNotNull);
    expect(got!['h1'], 'LONG');
    expect(got['d1'], 'SHORT');
    expect(got['w1'], 'LONG');
    expect(got['score'], 70);
    expect(got['blocked'], false);
    expect(got['act'], 'LONG');
    expect(got['boRefD'], 'BTCUSDT|D|1|LONG|2|1');
    expect(got['at'], isA<String>());

    store.record('BTCUSDT', {
      'h1': 'SHORT',
      'd1': 'SHORT',
      'w1': 'none',
      'score': 50,
      'threshold': 50,
      'blocked': true,
      'act': 'none',
      'text': '1H SHORT / 1D SHORT / 1W none = 50% SHORT -> blocked (missing reading)',
    });
    expect(store.peek('BTCUSDT')!['blocked'], true);
    expect(store.peek('BTCUSDT')!['h1'], 'SHORT');
  });
}
