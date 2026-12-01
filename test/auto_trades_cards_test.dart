import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trading_mt5/data/models/auto_trade_row.dart';
import 'package:trading_mt5/widgets/auto_trades_card.dart';

AutoTradeRow _running(String sym, double profit, {int ticket = 1}) => AutoTradeRow(
  tvSymbol: '${sym}USDT',
  mt5Symbol: '$sym.lv',
  status: AutoTradeStatus.running,
  isAutoManaged: true,
  isPaused: false,
  isLastTagged: false,
  direction: profit >= 0 ? 'buy' : 'sell',
  price: 2335.6,
  currentPrice: 2344.1,
  stopLoss: 667.8,
  takeProfit: 3447.4,
  profit: profit,
  pnlPercent: profit / 10,
  ticket: ticket,
  openedAt: DateTime.now().subtract(const Duration(hours: 2, minutes: 14)),
  startTag: 'BUY_OPEN1',
  startAt: 1792854000,
  investmentValue: 934.24,
  extraMargin: 11.4,
  liquidationPrice: 1912,
  currentVolume: 0.4,
  volumeMin: 0.01,
  volumeStep: 0.01,
  volumeMax: 100,
);

AutoTradeRow _waiting(
  String sym,
  AutoTradeStatus status, {
  String? reason,
  bool paused = false,
  String? vote1h,
  String? vote1d,
  String? vote1w,
  int? voteScore,
  String? voteAct,
}) => AutoTradeRow(
  tvSymbol: '${sym}USDT',
  mt5Symbol: '$sym.lv',
  status: status,
  isAutoManaged: true,
  isPaused: paused,
  isLastTagged: false,
  direction: status == AutoTradeStatus.waitingPending ? 'buy' : null,
  price: status == AutoTradeStatus.waitingPending ? 0.00512 : null,
  ticket: status == AutoTradeStatus.waitingPending ? 1662352578 : null,
  waitingReason: reason,
  vote1h: vote1h,
  vote1d: vote1d,
  vote1w: vote1w,
  voteScore: voteScore,
  voteThreshold: voteScore == null ? null : 50,
  voteAct: voteAct,
  desiredVolume: 40,
  sendVolume: 200,
  sendWhy: '30% at 197% margin, min = last fill 200',
  volumeMin: 1,
  volumeStep: 1,
  volumeMax: 1000,
);

Widget _host(List<AutoTradeRow> rows) => MaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(
      child: AutoTradesCard(
        rows: rows,
        onTogglePause: (_, _) {},
        onToggleLast: (_, _) {},
        onTerminate: (_) {},
        onChangeVolume: (_, _) {},
        onAddCopy: (_) {},
        onIgnite: (_) {},
        onFavorite: (_, _) {},
        historyPnlSince: 0,
        pnlSinceTimestamp: null,
        onResetPnlSince: () {},
        liveAccountPnl: 1.0,
      ),
    ),
  ),
);

void main() {
  final rows = [
    _running('ETHUSD', 3.42, ticket: 11),
    _running('ATOMUSD', -0.21, ticket: 12),
    _running('BTCUSD', 0, ticket: 13),
    _waiting('GALAUSD', AutoTradeStatus.waitingPending),
    _waiting('ADAUSD', AutoTradeStatus.waitingNoSignal, reason: 'MARGIN GATE: margin level 139.1% <= 150.0%'),
    _waiting('AAVEUSD', AutoTradeStatus.waitingNoSignal),
    _waiting('XRPUSD', AutoTradeStatus.waitingNoSignal, paused: true),
  ];

  for (final width in [420.0, 700.0, 1000.0, 1200.0, 1500.0]) {
    testWidgets('cards lay out without overflow at width $width', (tester) async {
      tester.view.physicalSize = Size(width, 3000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_host(rows));
      expect(tester.takeException(), isNull);
      expect(find.text('ETHUSD.lv'), findsOneWidget);
      expect(find.text('Order resting'), findsOneWidget);
      expect(find.text('Blocked'), findsOneWidget);
      expect(find.text('Paused'), findsOneWidget);
      expect(find.textContaining('3 running · 1 resting · 1 blocked · 2 waiting'), findsOneWidget);
      expect(find.textContaining('sends 200 (30% at 197% margin'), findsWidgets);
    });
  }

  testWidgets('waiting cards: resting first, then blocked, waiting, paused', (tester) async {
    tester.view.physicalSize = const Size(1500, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_host(rows));
    final order = ['GALAUSD.lv', 'ADAUSD.lv', 'AAVEUSD.lv', 'XRPUSD.lv']
        .map((s) => tester.getTopLeft(find.text(s)).dx)
        .toList();
    expect(order, [...order]..sort());
  });

  testWidgets('running cards always show Update/Close A (Hybrid only, 2026-11-07)', (tester) async {
    tester.view.physicalSize = const Size(1000, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_host(rows));
    expect(find.text('Update '), findsWidgets);
  });

  testWidgets('v1.6.48 card details: LAST badge, volume readout, menu icon inset, paused blink', (tester) async {
    tester.view.physicalSize = const Size(1500, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final base = _running('ETHUSD', 3.42);
    final row = AutoTradeRow(
      tvSymbol: base.tvSymbol,
      mt5Symbol: base.mt5Symbol,
      status: base.status,
      isAutoManaged: true,
      isPaused: true,
      isLastTagged: true,
      direction: 'buy',
      profit: 3.42,
      ticket: 11,
      currentVolume: 0.4,
      desiredVolume: 0.5,
      sendVolume: 0.3,
      sendWhy: '60% at 250% margin',
      volumeMin: 0.01,
      volumeStep: 0.01,
      volumeMax: 100,
    );
    await tester.pumpWidget(_host([row]));
    // LAST badge after 1:2000.
    expect(find.text('LAST'), findsOneWidget);
    final lastAt = tester.getTopLeft(find.text('LAST'));
    final levAt = tester.getTopLeft(find.text('1:2000'));
    expect(lastAt.dy > levAt.dy + 1 || lastAt.dx > levAt.dx, isTrue); // right of it, or wrapped below
    // Volume: running size struck through + new size, no extra text.
    final old = tester.widget<Text>(find.text('0.4'));
    expect(old.style?.decoration, TextDecoration.lineThrough);
    expect(find.text('0.5'), findsOneWidget);
    expect(find.textContaining('next open'), findsNothing);
    expect(find.textContaining('sends'), findsNothing);
    // More icon sits as far from the right edge as the title from the left.
    final card = tester.getRect(find.ancestor(of: find.text('ETHUSD.lv'), matching: find.byType(Container)).first);
    final titleInset = tester.getTopLeft(find.text('ETHUSD.lv')).dx - card.left;
    final iconInset = card.right - tester.getRect(find.byIcon(Icons.more_vert)).right;
    expect((iconInset - titleInset).abs(), lessThan(3));
    // Paused: the card's colour changes over time (slow blink).
    Color? colourNow() => (tester
                .widget<Container>(find.ancestor(of: find.text('ETHUSD.lv'), matching: find.byType(Container)).first)
                .decoration as BoxDecoration?)
            ?.color;
    final c0 = colourNow();
    await tester.pump(const Duration(milliseconds: 700));
    expect(colourNow(), isNot(c0));
  });

  testWidgets('running card controls live in the more menu; volume steps in place', (tester) async {
    tester.view.physicalSize = const Size(1500, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final changes = <double>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: AutoTradesCard(
            rows: [_running('ETHUSD', 3.42)],
            onTogglePause: (_, _) {},
            onToggleLast: (_, _) {},
            onTerminate: (_) {},
            onChangeVolume: (_, v) => changes.add(v),
            onAddCopy: (_) {},
            onIgnite: (_) {},
            onFavorite: (_, _) {},
            historyPnlSince: 0,
            pnlSinceTimestamp: null,
            onResetPnlSince: () {},
            liveAccountPnl: 1.0,
          ),
        ),
      ),
    ));
    expect(find.text('Terminate trade'), findsNothing);
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    expect(find.text('Volume'), findsNWidgets(2)); // card label + menu row
    for (final item in ['Pause', 'Add copy trade', 'Terminate trade']) {
      expect(find.text(item), findsOneWidget);
    }
    await tester.tap(find.byTooltip('Increase next-open volume'));
    await tester.pump();
    await tester.tap(find.byTooltip('Increase next-open volume'));
    await tester.pump();
    expect(changes, [0.41, 0.42]);
    expect(find.text('0.42'), findsOneWidget);
  });

  testWidgets('cards show the 1H/1D/1W vote record', (tester) async {
    tester.view.physicalSize = const Size(1000, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_host([
      _waiting(
        'ADAUSD',
        AutoTradeStatus.waitingNoSignal,
        vote1h: 'LONG',
        vote1d: 'SHORT',
        vote1w: 'LONG',
        voteScore: 70,
        voteAct: 'LONG',
      ),
    ]));
    expect(find.text('1H LONG'), findsOneWidget);
    expect(find.text('1D SHORT'), findsOneWidget);
    expect(find.text('1W LONG'), findsOneWidget);
    expect(find.textContaining('70%'), findsOneWidget);
  });
}
