import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:trading_mt5/core/core_storage.dart';
import 'package:trading_mt5/data/identity/sl_ratchet_store.dart';

void main() {
  test('SLL is ON by default and OFF only for the ticket the user toggled', () {
    final dir = Directory.systemTemp.createTempSync('tmt5_sll_toggle_test');
    try {
      final store = SlRatchetStore(CoreStorage.forRoot(dir.path));

      // No stored override means ON (the engine treats null as default-on).
      expect(store.sllEnabled(101), isNull);
      expect(store.sllEnabled(202), isNull);

      // Turning SLL off stores it for ticket 101 only.
      store.setSllEnabled(101, false);
      expect(store.sllEnabled(101), isFalse);
      expect(store.sllEnabled(202), isNull);

      // A locked rung keeps the OFF switch for that ticket.
      store.recordLock(101, 10);
      expect(store.highestThreshold(101), 10);
      expect(store.sllEnabled(101), isFalse);
      expect(store.sllEnabled(202), isNull);

      // Per-ticket choice survives reopening the store; nothing is global.
      final reopened = SlRatchetStore(CoreStorage.forRoot(dir.path));
      expect(reopened.sllEnabled(101), isFalse);
      expect(reopened.sllEnabled(202), isNull);

      // Turning it back on restores just ticket 101.
      reopened.setSllEnabled(101, true);
      expect(reopened.sllEnabled(101), isTrue);
      expect(reopened.sllEnabled(202), isNull);
    } finally {
      dir.deleteSync(recursive: true);
    }
  });
}
