import 'dart:convert';

import '../models/range_result.dart';
import '../models/signal.dart';
import 'cdp_client.dart';
import 'popups.dart';

/// Strict, scriptIdPart-filtered reads from only the two custom scripts —
/// ported 1:1 from lib/signals.js. Every reader here evaluates a JS
/// expression that walks TradingView's internal chart model
/// (`dataSources()` -> `_graphics._primitivesCollection`) directly, exactly
/// as the original did; only the transport (CdpClient.evaluate) changed.

double? _round(num? v) => v == null ? null : (v * 1e8).round() / 1e8;

String _buildSourceReaderExpr(String scriptPart, List<String> collections) {
  final keys = jsonEncode(collections);
  return '''(function() {
    var chart = window.TradingViewApi._activeChartWidgetWV.value()._chartWidget;
    var sources = chart.model().model().dataSources();
    var result = { found: false, meta: null, collections: {} };
    var wantKeys = $keys;
    for (var si = 0; si < sources.length; si++) {
      var s = sources[si];
      if (!s.metaInfo) continue;
      var part = '';
      var name = '';
      try {
        var m = s.metaInfo();
        part = m.scriptIdPart || '';
        name = m.description || m.shortDescription || '';
      } catch (e) {}
      if (part !== ${jsonEncode(scriptPart)}) continue;
      result.found = true;
      result.meta = { name: name, scriptIdPart: part };
      var g = s._graphics;
      if (!g || !g._primitivesCollection) continue;
      var pc = g._primitivesCollection;
      for (var ci = 0; ci < wantKeys.length; ci++) {
        var ck = wantKeys[ci];
        var items = [];
        try {
          var outer = pc[ck];
          if (outer && typeof outer.forEach === 'function') {
            outer.forEach(function(mapVal, mapKey) {
              if (!mapVal) return;
              if (mapVal._primitivesDataById && mapVal._primitivesDataById.size > 0) {
                mapVal._primitivesDataById.forEach(function(v, id) { items.push({ mapKey: mapKey, id: id, raw: v }); });
              } else if (typeof mapVal.get === 'function') {
                try {
                  var inner = mapVal.get(false);
                  if (inner && inner._primitivesDataById) {
                    inner._primitivesDataById.forEach(function(v, id) { items.push({ mapKey: mapKey, id: id, raw: v }); });
                  }
                } catch (e) {}
              }
            });
          }
        } catch (e) {}
        result.collections[ck] = items;
      }
    }
    return result;
  })()''';
}

class LabelReading {
  const LabelReading({required this.text, required this.price});
  final String text;
  final double? price;
}

Future<List<LabelReading>> readLabels(CdpClient cdp, String scriptPart) async {
  final raw =
      await cdp.evaluate(_buildSourceReaderExpr(scriptPart, ['dwglabels']))
          as Map<String, dynamic>?;
  if (raw?['found'] != true) return const [];
  final items = ((raw?['collections']?['dwglabels'] as List?) ?? const [])
      .cast<Map<String, dynamic>>();
  return items
      .map((it) {
        final v = (it['raw'] as Map?)?.cast<String, dynamic>() ?? const {};
        return LabelReading(
          text: (v['t'] ?? '').toString(),
          price: _round(v['y'] as num?),
        );
      })
      .where((l) => l.text.isNotEmpty || l.price != null)
      .toList();
}

class BoxReading {
  const BoxReading({required this.high, required this.low});
  final double high;
  final double low;
}

Future<List<BoxReading>> readBoxes(CdpClient cdp, String scriptPart) async {
  final raw =
      await cdp.evaluate(_buildSourceReaderExpr(scriptPart, ['dwgboxes']))
          as Map<String, dynamic>?;
  if (raw?['found'] != true) return const [];
  final items = ((raw?['collections']?['dwgboxes'] as List?) ?? const [])
      .cast<Map<String, dynamic>>();
  final out = <BoxReading>[];
  for (final it in items) {
    final v = (it['raw'] as Map?)?.cast<String, dynamic>() ?? const {};
    final y1 = v['y1'] as num?, y2 = v['y2'] as num?;
    if (y1 == null || y2 == null) continue;
    out.add(
      BoxReading(
        high: _round(y1 > y2 ? y1 : y2)!,
        low: _round(y1 < y2 ? y1 : y2)!,
      ),
    );
  }
  return out;
}

Future<List<ZigzagSegment>> readLines(CdpClient cdp, String scriptPart) async {
  final raw =
      await cdp.evaluate(_buildSourceReaderExpr(scriptPart, ['dwglines']))
          as Map<String, dynamic>?;
  if (raw?['found'] != true) return const [];
  final items = ((raw?['collections']?['dwglines'] as List?) ?? const [])
      .cast<Map<String, dynamic>>();
  final out = <ZigzagSegment>[];
  for (final it in items) {
    final v = (it['raw'] as Map?)?.cast<String, dynamic>() ?? const {};
    final y1 = v['y1'] as num?;
    if (y1 == null) continue;
    final y2 = (v['y2'] as num?) ?? y1;
    out.add(
      ZigzagSegment(
        x1: (v['x1'] as num?)?.toDouble() ?? 0,
        y1: y1.toDouble(),
        x2: (v['x2'] as num?)?.toDouble() ?? 0,
        y2: y2.toDouble(),
        horizontal: y1 == y2,
      ),
    );
  }
  return out;
}

class ParsedTable {
  const ParsedTable({required this.tableId, required this.rows});
  final int tableId;
  final List<String> rows;
}

Future<List<ParsedTable>> readTables(CdpClient cdp, String scriptPart) async {
  final raw =
      await cdp.evaluate(_buildSourceReaderExpr(scriptPart, ['dwgtablecells']))
          as Map<String, dynamic>?;
  if (raw?['found'] != true) return const [];
  final cells = ((raw?['collections']?['dwgtablecells'] as List?) ?? const [])
      .cast<Map<String, dynamic>>();
  final tables = <int, Map<int, Map<int, String>>>{};
  for (final it in cells) {
    final v = (it['raw'] as Map?)?.cast<String, dynamic>() ?? const {};
    final tid = (v['tid'] as num?)?.toInt() ?? 0;
    final row = (v['row'] as num?)?.toInt() ?? 0;
    final col = (v['col'] as num?)?.toInt() ?? 0;
    (tables[tid] ??= {})[row] ??= {};
    tables[tid]![row]![col] = (v['t'] ?? '').toString();
  }
  final out = <ParsedTable>[];
  for (final entry in tables.entries) {
    final rowNums = entry.value.keys.toList()..sort();
    final lines = <String>[];
    for (final rn in rowNums) {
      final cols = entry.value[rn]!;
      final colNums = cols.keys.toList()..sort();
      final line = colNums
          .map((cn) => cols[cn]!)
          .where((s) => s.isNotEmpty)
          .join(' | ');
      if (line.isNotEmpty) lines.add(line);
    }
    out.add(ParsedTable(tableId: entry.key, rows: lines));
  }
  return out;
}

Future<Map<String, String>> readStudyValues(
  CdpClient cdp,
  String scriptPart,
) async {
  final expr =
      '''(function() {
    var chart = window.TradingViewApi._activeChartWidgetWV.value()._chartWidget;
    var sources = chart.model().model().dataSources();
    for (var si = 0; si < sources.length; si++) {
      var s = sources[si];
      if (!s.metaInfo) continue;
      var part = '';
      try { var m = s.metaInfo(); part = m.scriptIdPart || ''; } catch (e) {}
      if (part !== ${jsonEncode(scriptPart)}) continue;
      var values = {};
      try {
        var dwv = s.dataWindowView();
        if (dwv) {
          var items = dwv.items();
          if (items) {
            for (var i = 0; i < items.length; i++) {
              var item = items[i];
              if (item._value && item._value !== '∅' && item._title) values[item._title] = item._value;
            }
          }
        }
      } catch (e) {}
      return { found: true, values: values };
    }
    return { found: false, values: {} };
  })()''';
  final raw = await cdp.evaluate(expr) as Map<String, dynamic>?;
  return ((raw?['values'] as Map?) ?? const {}).map(
    (k, v) => MapEntry(k.toString(), v.toString()),
  );
}

class MsbReading {
  const MsbReading({
    required this.labels,
    required this.boxes,
    required this.lines,
    required this.tables,
  });
  final List<LabelReading> labels;
  final List<BoxReading> boxes;
  final List<ZigzagSegment> lines;
  final List<ParsedTable> tables;
}

class RsiReading {
  const RsiReading({required this.values});
  final Map<String, String> values;
}

/// worm_10_26 + spy_9_26 combined read, for the third decision technique
/// (2026-10-14). ONE evaluate() call across both scripts, same
/// single-round-trip discipline as every other reader here. Confirmed
/// directly with the user, after an initial wrong guess (continuous
/// "SuperTrend Buy"/"SuperTrend Sell" trend-state flags), exactly which
/// plot each spec case maps to:
///
/// - `New Higher High`/`New Lower Low` -> [Worm10Check.zigzag]'s hh/ll tags.
/// - `BUY`/`SELL` (all-caps, worm_9_26 heritage) -> [Worm10Check.zigzag]'s
///   buy/sell tags - drives the CLOSE-signal "case 3" only ("if you view
///   the buy/sell signals in technique 1 ... case 3 are the buy/sell
///   zigzag signals, not buy/sell supertrend signals").
/// - `Buy`/`Sell` (mixed case, discrete Supertrend entry, same plots
///   [readSupertrendSignals] already reads) -> [Worm10Check.supertrend] -
///   drives the OPEN-signal "case 1" confluence's "supertrend need to be
///   X" leg only ("worm 10 has two buy signals and two sell signals ...
///   one (buy/sell) for super trend ... those signals are for case 1
///   open signals").
/// - The continuous `SuperTrend Buy`/`SuperTrend Sell` trend-state flags
///   are NOT read at all, same reasoning as [readSupertrendSignals].
/// - spy_9_26's five RSI zone plots -> [Worm10Check.rsiZones].
Future<Worm10Check> readWorm10Signals(
  CdpClient cdp,
  String symbol,
  String worm10ScriptIdPart,
  String rsiScriptIdPart, {
  void Function(String message)? onDebugError,
}) async {
  final expr =
      '''(function() {
    try {
      var chart = window.TradingViewApi._activeChartWidgetWV.value()._chartWidget;
      var sources = chart.model().model().dataSources();
      var worm10Src = null, rsiSrc = null;
      for (var si = 0; si < sources.length; si++) {
        var s = sources[si];
        var part = '';
        try { part = s.metaInfo().scriptIdPart || ''; } catch (e) {}
        if (part === ${jsonEncode(worm10ScriptIdPart)}) worm10Src = s;
        if (part === ${jsonEncode(rsiScriptIdPart)}) rsiSrc = s;
      }
      if (!worm10Src) return { error: 'worm_10_26 not found' };
      if (!rsiSrc) return { error: 'spy_9_26 not found' };
      // 2026-10-25 - never read plots from a series that hasn't loaded
      // THIS symbol (a stuck feed kept LTCUSDT's daily bars under every
      // other pair's label, see chartDataMismatchReason).
      var mainSeries = chart.model().mainSeries();
      if (typeof mainSeries.isLoading === 'function' && mainSeries.isLoading()) {
        return { error: 'main series still loading - refusing to read' };
      }
      var loadedInfo = typeof mainSeries.symbolInfo === 'function' ? mainSeries.symbolInfo() : null;
      function tickerBase(s) {
        var v = String(s || '').trim().toUpperCase();
        if (v.indexOf(':') !== -1) v = v.split(':').pop();
        if (v.indexOf('/') !== -1) v = v.split('/')[0];
        if (v.indexOf('_') !== -1) v = v.split('_')[0];
        return v.replace(/USDT/g, '').replace(/\\.PERP/g, '');
      }
      var loadedName = loadedInfo ? (loadedInfo.name || loadedInfo.ticker || '') : '';
      if (!loadedName || tickerBase(loadedName) !== tickerBase(${jsonEncode(symbol)})) {
        return { error: 'main series holds ' + (loadedName || 'nothing') + ', not ' + ${jsonEncode(symbol)} + ' - refusing to read' };
      }

      function colOf(plotId) {
        var num = parseInt((String(plotId).match(/(\\d+)\$/) || [])[1], 10);
        return num + 1;
      }
      function findCol(src, title) {
        var meta = src.metaInfo();
        var styles = meta.styles || {};
        for (var sk in styles) {
          var se = styles[sk];
          if (se && se.title === title) return colOf(sk);
        }
        return null;
      }
      function rowsOf(s) {
        var items = (s._data && s._data._items) ? s._data._items : null;
        var out = [];
        if (!items) return out;
        var total = items.length !== undefined ? items.length : Object.keys(items).length;
        for (var r = 0; r < total; r++) {
          var item = items[r];
          if (!item) continue;
          out.push(item.value || item);
        }
        return out;
      }
      var isNum = function (v) { return typeof v === 'number' && !isNaN(v) && v !== 0; };

      var hhCol = findCol(worm10Src, 'New Higher High');
      var llCol = findCol(worm10Src, 'New Lower Low');
      var zBuyCol = findCol(worm10Src, 'BUY');
      var zSellCol = findCol(worm10Src, 'SELL');
      var stBuyCol = findCol(worm10Src, 'Buy');
      var stSellCol = findCol(worm10Src, 'Sell');
      if (hhCol == null || llCol == null || zBuyCol == null || zSellCol == null ||
          stBuyCol == null || stSellCol == null) {
        return { error: 'worm_10_26 plot columns not found (hh=' + hhCol + ' ll=' + llCol +
          ' zBuy=' + zBuyCol + ' zSell=' + zSellCol + ' stBuy=' + stBuyCol + ' stSell=' + stSellCol + ')' };
      }

      var rsiBlueCol = findCol(rsiSrc, 'RSI &lt;= 20% (Blue)');
      var rsiPurpleCol = findCol(rsiSrc, 'RSI 20-35% (Purple)');
      var rsiWhiteCol = findCol(rsiSrc, 'RSI 35-65% (White)');
      var rsiGreenCol = findCol(rsiSrc, 'RSI 65-80% (Green)');
      var rsiYellowCol = findCol(rsiSrc, 'RSI &gt;= 80% (Yellow)');
      if (rsiBlueCol == null || rsiPurpleCol == null || rsiWhiteCol == null ||
          rsiGreenCol == null || rsiYellowCol == null) {
        return { error: 'spy_9_26 RSI zone columns not found (blue=' + rsiBlueCol +
          ' purple=' + rsiPurpleCol + ' white=' + rsiWhiteCol + ' green=' + rsiGreenCol +
          ' yellow=' + rsiYellowCol + ')' };
      }

      var zigzagSignals = [];
      var supertrendSignals = [];
      var latestBarTime = 0;
      var worm10Rows = rowsOf(worm10Src);
      var sortedRows = [];
      for (var r = 0; r < worm10Rows.length; r++) {
        var row = worm10Rows[r];
        var t = row[0];
        if (typeof t !== 'number') continue;
        sortedRows.push(row);
      }
      sortedRows.sort(function (a, b) { return a[0] - b[0]; });
      // 2026-10-17 - "New Higher High"/"New Lower Low" print on EVERY bar
      // that's a fresh local extreme within an ongoing swing, not just
      // the one bar the real zigzag pivot/label finally settles on - a
      // sustained decline can print several separate HH/LL occurrences
      // before the swing reverses. An earlier attempt to de-duplicate
      // these HERE (by raw tag, before classification) was wrong: two LL
      // prints a few hours apart can resolve to DIFFERENT, both-
      // meaningful event kinds (buyOpen1 vs. the weaker sellClose1)
      // depending on Supertrend's state at each one - collapsing by raw
      // tag could silently discard a real close signal in favor of a
      // later, unrelated open signal (confirmed live: a real SHORT's true
      // close signal at Oct 13 00:00 got discarded this way). Every raw
      // occurrence is emitted here, unfiltered - [deriveWorm10Events]
      // does the de-duplication AFTER classification, where it can tell
      // the two apart.
      var wasZBuy = false, wasZSell = false;
      for (var r = 0; r < sortedRows.length; r++) {
        var row = sortedRows[r];
        var t = row[0];
        if (t > latestBarTime) latestBarTime = t;
        if (isNum(row[hhCol])) zigzagSignals.push({ time: t, tag: 'HH' });
        if (isNum(row[llCol])) zigzagSignals.push({ time: t, tag: 'LL' });
        var isZBuy = isNum(row[zBuyCol]);
        var isZSell = isNum(row[zSellCol]);
        if (isZBuy && !wasZBuy) zigzagSignals.push({ time: t, tag: 'BUY' });
        if (isZSell && !wasZSell) zigzagSignals.push({ time: t, tag: 'SELL' });
        wasZBuy = isZBuy; wasZSell = isZSell;
        if (isNum(row[stBuyCol])) supertrendSignals.push({ time: t, tag: 'BUY' });
        if (isNum(row[stSellCol])) supertrendSignals.push({ time: t, tag: 'SELL' });
      }
      zigzagSignals.sort(function (a, b) { return (a.time || 0) - (b.time || 0); });
      supertrendSignals.sort(function (a, b) { return (a.time || 0) - (b.time || 0); });

      // Each RSI zone title resolves to a shared "line" plot that always
      // carries the SAME raw RSI value regardless of which zone is active
      // (TradingView's own conditional-coloring construct: one value plot
      // paired with a separate, untitled "colorer" plot immediately after
      // it in the plot list - confirmed live, 2026-10-14, via
      // metaInfo().plots: plot_0 "line" (Yellow) + plot_1 "colorer", plot_2
      // "line" (Green) + plot_3 "colorer", etc.). The colorer is `null`
      // when that zone is NOT active for the bar and a small zone-index
      // number (0 for Yellow, seen live) when it IS - so the zone check
      // must read `lineCol + 1`, not the line column itself, and must NOT
      // exclude 0 (unlike [isNum] above, since 0 is a genuine "active"
      // value here) - reading the line column directly, as before,
      // silently misclassified every single bar as "blue" (checked first)
      // since that raw value is virtually never exactly zero.
      function isActiveColorer(v) {
        return typeof v === 'number' && !isNaN(v);
      }

      var rsiZones = [];
      var rsiRows = rowsOf(rsiSrc);
      for (var rr = 0; rr < rsiRows.length; rr++) {
        var rrow = rsiRows[rr];
        var rt = rrow[0];
        if (typeof rt !== 'number') continue;
        if (isActiveColorer(rrow[rsiBlueCol + 1])) rsiZones.push({ time: rt, zone: 'blue' });
        else if (isActiveColorer(rrow[rsiPurpleCol + 1])) rsiZones.push({ time: rt, zone: 'purple' });
        else if (isActiveColorer(rrow[rsiWhiteCol + 1])) rsiZones.push({ time: rt, zone: 'white' });
        else if (isActiveColorer(rrow[rsiGreenCol + 1])) rsiZones.push({ time: rt, zone: 'green' });
        else if (isActiveColorer(rrow[rsiYellowCol + 1])) rsiZones.push({ time: rt, zone: 'yellow' });
      }
      rsiZones.sort(function (a, b) { return (a.time || 0) - (b.time || 0); });

      return {
        zigzagSignals: zigzagSignals,
        supertrendSignals: supertrendSignals,
        rsiZones: rsiZones,
        latestBarTime: latestBarTime || null
      };
    } catch (e) {
      return { error: String(e && e.message || e) };
    }
  })()''';
  final raw = await cdp.evaluate(expr) as Map<String, dynamic>?;
  if (raw?['error'] != null) {
    onDebugError?.call(raw!['error'].toString());
  }
  final zigzagSignals = ((raw?['zigzagSignals'] as List?) ?? const [])
      .cast<Map<String, dynamic>>()
      .map(Signal.fromJson)
      .toList();
  final supertrendSignals = ((raw?['supertrendSignals'] as List?) ?? const [])
      .cast<Map<String, dynamic>>()
      .map(Signal.fromJson)
      .toList();
  final latestBarTime = (raw?['latestBarTime'] as num?)?.toInt();
  final rsiZoneMap = {
    'blue': RsiZone.blue,
    'purple': RsiZone.purple,
    'white': RsiZone.white,
    'green': RsiZone.green,
    'yellow': RsiZone.yellow,
  };
  final rsiZones = ((raw?['rsiZones'] as List?) ?? const [])
      .cast<Map<String, dynamic>>()
      .map(
        (m) => RsiZoneSample(
          zone: rsiZoneMap[m['zone'] as String]!,
          time: (m['time'] as num).toInt(),
        ),
      )
      .toList();
  return Worm10Check(
    symbol: symbol,
    zigzag: BuySellCheck(symbol: symbol, signals: zigzagSignals, latestBarTime: latestBarTime),
    supertrend: BuySellCheck(symbol: symbol, signals: supertrendSignals, latestBarTime: latestBarTime),
    rsiZones: rsiZones,
    latestBarTime: latestBarTime,
  );
}

// ============================================================================
// Sequential spy -> worm reads (2026-11-30, per the user's item 2). The two
// scripts stay attached; only the READ is deliberately serialised. Each script
// is read on its own, snapshotted in memory against its own TradingView bar
// time, and the two snapshots are merged only when they agree on the bar. A
// popup that appears between "before" and "after" a read is closed (X only)
// and that script is read once more; a second popup, a missing script, a
// symbol/loading mismatch, or a bar-time disagreement between two populated
// snapshots is a hard failure - the caller skips the whole cycle and caches
// nothing. A script whose data window has not populated yet (barTime <= 0) is
// an empty, NOT-READY snapshot, not a failed read: the caller's settle ladder
// waits it out instead of tripping the TradingView watchdog (v1.6.87).
// ============================================================================

class Worm10ReadResult {
  const Worm10ReadResult({
    this.check,
    this.error,
    this.spyBarTime,
    this.wormBarTime,
    this.reReadAfterPopup = false,
  });

  final Worm10Check? check;
  final String? error;
  final int? spyBarTime;
  final int? wormBarTime;
  final bool reReadAfterPopup;

  bool get ok => error == null && check != null;
}

/// One script's in-memory view for a single TradingView bar. Kept public so
/// the merge rule can be unit-tested without a live CDP connection.
class SequentialScriptSnapshot {
  const SequentialScriptSnapshot({
    required this.barTime,
    this.zigzagSignals = const [],
    this.supertrendSignals = const [],
    this.rsiZones = const [],
  });

  final int barTime;

  /// False until TradingView has actually populated this script's data window
  /// for the switched chart. Zero is the sentinel for "not ready", never a
  /// real bar time to merge against.
  bool get hasBars => barTime > 0;

  final List<Signal> zigzagSignals;
  final List<Signal> supertrendSignals;
  final List<RsiZoneSample> rsiZones;
}

/// Merges the two snapshots only on a common TradingView bar. Never mixes a
/// spy reading from one candle with a worm reading from another, and never
/// carries a zone from a newer/older bar into the vote.
({Worm10Check? check, String? error}) mergeSequentialWorm10Snapshots({
  required String symbol,
  required SequentialScriptSnapshot spy,
  required SequentialScriptSnapshot worm,
}) {
  // A script that has not populated yet has no bar to merge on. Return an
  // explicitly not-ready check (null bar time, no signals, no zones) instead
  // of a "bar-time mismatch" error: the caller skips this cycle and waits,
  // without counting it as bad indicator data (v1.6.87).
  if (!spy.hasBars || !worm.hasBars) {
    return (
      check: Worm10Check(
        symbol: symbol,
        zigzag: BuySellCheck(symbol: symbol, signals: const [], latestBarTime: null),
        supertrend: BuySellCheck(symbol: symbol, signals: const [], latestBarTime: null),
        rsiZones: const [],
        latestBarTime: null,
      ),
      error: null,
    );
  }

  final snapshots = <String, Map<int, SequentialScriptSnapshot>>{
    'spy': {spy.barTime: spy},
    'worm': {worm.barTime: worm},
  };
  final commonBars = snapshots['spy']!.keys
      .where(snapshots['worm']!.containsKey)
      .toList()
    ..sort();
  if (commonBars.isEmpty) {
    return (
      check: null,
      error: 'bar-time mismatch: spy@${spy.barTime} worm@${worm.barTime}',
    );
  }
  final barTime = commonBars.last;
  final spySnap = snapshots['spy']![barTime]!;
  final wormSnap = snapshots['worm']![barTime]!;
  return (
    check: Worm10Check(
      symbol: symbol,
      zigzag: BuySellCheck(
        symbol: symbol,
        signals: wormSnap.zigzagSignals,
        latestBarTime: barTime,
      ),
      supertrend: BuySellCheck(
        symbol: symbol,
        signals: wormSnap.supertrendSignals,
        latestBarTime: barTime,
      ),
      rsiZones: spySnap.rsiZones.where((z) => z.time <= barTime).toList(),
      latestBarTime: barTime,
    ),
    error: null,
  );
}

const _sequentialZoneWire = <String, RsiZone>{
  'blue': RsiZone.blue,
  'purple': RsiZone.purple,
  'white': RsiZone.white,
  'green': RsiZone.green,
  'yellow': RsiZone.yellow,
};

String _popupKey(TvPopup p) => '${p.kind}|${p.text}';

List<String> _popupKeys(List<TvPopup> popups) =>
    popups.map(_popupKey).toSet().toList()..sort();

bool _newPopupAppeared(List<TvPopup> before, List<TvPopup> after) {
  final seen = _popupKeys(before).toSet();
  return _popupKeys(after).any((k) => !seen.contains(k));
}

Future<List<TvPopup>> _safeFindPopups(CdpClient cdp) async {
  try {
    return await findTvPopups(cdp);
  } catch (_) {
    return const [];
  }
}

Future<SequentialScriptSnapshot> _readSpySnapshot(
  CdpClient cdp,
  String symbol,
  String rsiScriptIdPart,
) async {
  final expr = '''(function() {
    try {
      var chart = window.TradingViewApi._activeChartWidgetWV.value()._chartWidget;
      var sources = chart.model().model().dataSources();
      var src = null;
      for (var si = 0; si < sources.length; si++) {
        var s = sources[si];
        var part = "";
        try { part = s.metaInfo().scriptIdPart || ""; } catch (e) {}
        if (part === ${jsonEncode(rsiScriptIdPart)}) src = s;
      }
      if (!src) return { error: "spy_9_26 not found" };

      var mainSeries = chart.model().mainSeries();
      if (typeof mainSeries.isLoading === "function" && mainSeries.isLoading()) {
        return { error: "main series still loading - refusing to read" };
      }
      var loadedInfo = typeof mainSeries.symbolInfo === "function" ? mainSeries.symbolInfo() : null;
      function tickerBase(s) {
        var v = String(s || "").trim().toUpperCase();
        if (v.indexOf(":") !== -1) v = v.split(":").pop();
        if (v.indexOf("/") !== -1) v = v.split("/")[0];
        if (v.indexOf("_") !== -1) v = v.split("_")[0];
        return v.replace(/USDT/g, "").replace(/\\.PERP/g, "");
      }
      var loadedName = loadedInfo ? (loadedInfo.name || loadedInfo.ticker || "") : "";
      if (!loadedName || tickerBase(loadedName) !== tickerBase(${jsonEncode(symbol)})) {
        return { error: "main series holds " + (loadedName || "nothing") + ", not " + ${jsonEncode(symbol)} + " - refusing to read" };
      }

      function colOf(plotId) {
        var num = parseInt((String(plotId).match(/(\\d+)\$/) || [])[1], 10);
        return num + 1;
      }
      function findCol(src, title) {
        var meta = src.metaInfo();
        var styles = meta.styles || {};
        for (var sk in styles) {
          var se = styles[sk];
          if (se && se.title === title) return colOf(sk);
        }
        return null;
      }
      var blue = findCol(src, "RSI &lt;= 20% (Blue)");
      var purple = findCol(src, "RSI 20-35% (Purple)");
      var white = findCol(src, "RSI 35-65% (White)");
      var green = findCol(src, "RSI 65-80% (Green)");
      var yellow = findCol(src, "RSI &gt;= 80% (Yellow)");
      if (blue == null || purple == null || white == null || green == null || yellow == null) {
        return { error: "spy_9_26 RSI zone columns not found (blue=" + blue + " purple=" + purple +
          " white=" + white + " green=" + green + " yellow=" + yellow + ")" };
      }
      function isActiveColorer(v) { return typeof v === "number" && !isNaN(v); }
      function rowsOf(s) {
        var items = (s._data && s._data._items) ? s._data._items : null;
        var out = [];
        if (!items) return out;
        var total = items.length !== undefined ? items.length : Object.keys(items).length;
        for (var r = 0; r < total; r++) {
          var item = items[r];
          if (!item) continue;
          out.push(item.value || item);
        }
        return out;
      }

      var rows = rowsOf(src);
      var zones = [];
      var latest = 0;
      for (var r = 0; r < rows.length; r++) {
        var row = rows[r];
        var t = row[0];
        if (typeof t !== "number") continue;
        if (t > latest) latest = t;
        if (isActiveColorer(row[blue + 1])) zones.push({ time: t, zone: "blue" });
        else if (isActiveColorer(row[purple + 1])) zones.push({ time: t, zone: "purple" });
        else if (isActiveColorer(row[white + 1])) zones.push({ time: t, zone: "white" });
        else if (isActiveColorer(row[green + 1])) zones.push({ time: t, zone: "green" });
        else if (isActiveColorer(row[yellow + 1])) zones.push({ time: t, zone: "yellow" });
      }
      zones.sort(function (a, b) { return (a.time || 0) - (b.time || 0); });
      return { latestBarTime: latest || null, rsiZones: zones };
    } catch (e) {
      return { error: String(e && e.message || e) };
    }
  })()''';
  final raw = await cdp.evaluate(expr) as Map<String, dynamic>?;
  final error = raw?['error'];
  if (error != null) throw FormatException(error.toString());
  final rawBarTime = (raw?['latestBarTime'] as num?)?.toInt() ?? 0;
  // Empty/zero bar time = this script has not populated for the switched
  // chart yet. Keep an empty in-memory snapshot so the caller can wait for
  // real bars; it is NOT a failed read (v1.6.87).
  final barTime = rawBarTime > 0 ? rawBarTime : 0;
  final zones = ((raw?['rsiZones'] as List?) ?? const [])
      .cast<Map<String, dynamic>>()
      .map(
        (m) => RsiZoneSample(
          zone: _sequentialZoneWire[m['zone'] as String] ?? RsiZone.blue,
          time: (m['time'] as num).toInt(),
        ),
      )
      .toList();
  return SequentialScriptSnapshot(barTime: barTime, rsiZones: zones);
}

Future<SequentialScriptSnapshot> _readWormSnapshot(
  CdpClient cdp,
  String symbol,
  String wormScriptIdPart,
) async {
  final expr = '''(function() {
    try {
      var chart = window.TradingViewApi._activeChartWidgetWV.value()._chartWidget;
      var sources = chart.model().model().dataSources();
      var src = null;
      for (var si = 0; si < sources.length; si++) {
        var s = sources[si];
        var part = "";
        try { part = s.metaInfo().scriptIdPart || ""; } catch (e) {}
        if (part === ${jsonEncode(wormScriptIdPart)}) src = s;
      }
      if (!src) return { error: "worm_10_26 not found" };

      var mainSeries = chart.model().mainSeries();
      if (typeof mainSeries.isLoading === "function" && mainSeries.isLoading()) {
        return { error: "main series still loading - refusing to read" };
      }
      var loadedInfo = typeof mainSeries.symbolInfo === "function" ? mainSeries.symbolInfo() : null;
      function tickerBase(s) {
        var v = String(s || "").trim().toUpperCase();
        if (v.indexOf(":") !== -1) v = v.split(":").pop();
        if (v.indexOf("/") !== -1) v = v.split("/")[0];
        if (v.indexOf("_") !== -1) v = v.split("_")[0];
        return v.replace(/USDT/g, "").replace(/\\.PERP/g, "");
      }
      var loadedName = loadedInfo ? (loadedInfo.name || loadedInfo.ticker || "") : "";
      if (!loadedName || tickerBase(loadedName) !== tickerBase(${jsonEncode(symbol)})) {
        return { error: "main series holds " + (loadedName || "nothing") + ", not " + ${jsonEncode(symbol)} + " - refusing to read" };
      }

      function colOf(plotId) {
        var num = parseInt((String(plotId).match(/(\\d+)\$/) || [])[1], 10);
        return num + 1;
      }
      function findCol(src, title) {
        var meta = src.metaInfo();
        var styles = meta.styles || {};
        for (var sk in styles) {
          var se = styles[sk];
          if (se && se.title === title) return colOf(sk);
        }
        return null;
      }
      var hh = findCol(src, "New Higher High");
      var ll = findCol(src, "New Lower Low");
      var zBuy = findCol(src, "BUY");
      var zSell = findCol(src, "SELL");
      var stBuy = findCol(src, "Buy");
      var stSell = findCol(src, "Sell");
      if (hh == null || ll == null || zBuy == null || zSell == null || stBuy == null || stSell == null) {
        return { error: "worm_10_26 plot columns not found (hh=" + hh + " ll=" + ll +
          " zBuy=" + zBuy + " zSell=" + zSell + " stBuy=" + stBuy + " stSell=" + stSell + ")" };
      }
      var isNum = function (v) { return typeof v === "number" && !isNaN(v) && v !== 0; };
      function rowsOf(s) {
        var items = (s._data && s._data._items) ? s._data._items : null;
        var out = [];
        if (!items) return out;
        var total = items.length !== undefined ? items.length : Object.keys(items).length;
        for (var r = 0; r < total; r++) {
          var item = items[r];
          if (!item) continue;
          out.push(item.value || item);
        }
        return out;
      }
      var rows = rowsOf(src);
      var sorted = [];
      for (var r = 0; r < rows.length; r++) {
        var row = rows[r];
        if (typeof row[0] !== "number") continue;
        sorted.push(row);
      }
      sorted.sort(function (a, b) { return a[0] - b[0]; });

      var zigzag = [];
      var supertrend = [];
      var latest = 0;
      var wasZBuy = false, wasZSell = false;
      for (var r = 0; r < sorted.length; r++) {
        var row = sorted[r];
        var t = row[0];
        if (t > latest) latest = t;
        if (isNum(row[hh])) zigzag.push({ time: t, tag: "HH" });
        if (isNum(row[ll])) zigzag.push({ time: t, tag: "LL" });
        var zBuyNow = isNum(row[zBuy]);
        var zSellNow = isNum(row[zSell]);
        if (zBuyNow && !wasZBuy) zigzag.push({ time: t, tag: "BUY" });
        if (zSellNow && !wasZSell) zigzag.push({ time: t, tag: "SELL" });
        wasZBuy = zBuyNow; wasZSell = zSellNow;
        if (isNum(row[stBuy])) supertrend.push({ time: t, tag: "BUY" });
        if (isNum(row[stSell])) supertrend.push({ time: t, tag: "SELL" });
      }
      zigzag.sort(function (a, b) { return (a.time || 0) - (b.time || 0); });
      supertrend.sort(function (a, b) { return (a.time || 0) - (b.time || 0); });
      return { latestBarTime: latest || null, zigzagSignals: zigzag, supertrendSignals: supertrend };
    } catch (e) {
      return { error: String(e && e.message || e) };
    }
  })()''';
  final raw = await cdp.evaluate(expr) as Map<String, dynamic>?;
  final error = raw?['error'];
  if (error != null) throw FormatException(error.toString());
  final rawBarTime = (raw?['latestBarTime'] as num?)?.toInt() ?? 0;
  // Same not-ready rule as spy_9_26: an unpopulated worm data window is an
  // empty snapshot for the settle ladder, not a hard read failure that would
  // reload/restart TradingView on every pair (v1.6.87).
  final barTime = rawBarTime > 0 ? rawBarTime : 0;
  final zigzag = ((raw?['zigzagSignals'] as List?) ?? const [])
      .cast<Map<String, dynamic>>()
      .map(Signal.fromJson)
      .toList();
  final supertrend = ((raw?['supertrendSignals'] as List?) ?? const [])
      .cast<Map<String, dynamic>>()
      .map(Signal.fromJson)
      .toList();
  return SequentialScriptSnapshot(
    barTime: barTime,
    zigzagSignals: zigzag,
    supertrendSignals: supertrend,
  );
}

Future<({SequentialScriptSnapshot? snapshot, String? error, bool reRead})> _readStageWithPopupRetry(
  CdpClient cdp, {
  required String stage,
  required Future<SequentialScriptSnapshot> Function() read,
  void Function(String message)? onDebugError,
  void Function(String stage, List<TvPopup> popups)? onPopup,
}) async {
  final before = await _safeFindPopups(cdp);
  try {
    var snapshot = await read();
    var after = await _safeFindPopups(cdp);
    if (!_newPopupAppeared(before, after)) {
      return (snapshot: snapshot, error: null, reRead: false);
    }

    final seen = _popupKeys(before).toSet();
    final appeared = after.where((p) => !seen.contains(_popupKey(p))).toList();
    onPopup?.call(stage, appeared);
    await closeTvPopups(
      cdp,
      log: (m, level) => onDebugError?.call('popup re-read [$stage]: $m'),
    );
    // Compare against the post-close state, not the original "before": the
    // same popup can return and must still fail after the one allowed re-read.
    final afterClose = await _safeFindPopups(cdp);
    if (afterClose.isNotEmpty) {
      return (
        snapshot: null,
        error: '$stage: popup still present after one close - skipping cycle',
        reRead: true,
      );
    }
    snapshot = await read();
    after = await _safeFindPopups(cdp);
    if (after.isNotEmpty) {
      return (
        snapshot: null,
        error: '$stage: popup appeared again after one re-read - skipping cycle',
        reRead: true,
      );
    }
    return (snapshot: snapshot, error: null, reRead: true);
  } catch (e) {
    return (snapshot: null, error: '$stage: $e', reRead: false);
  }
}

/// Spy first, then worm. See the section comment above for the failure rules.
Future<Worm10ReadResult> readWorm10SignalsSequential(
  CdpClient cdp,
  String symbol,
  String worm10ScriptIdPart,
  String rsiScriptIdPart, {
  void Function(String message)? onDebugError,
  void Function(String stage, List<TvPopup> popups)? onPopup,
}) async {
  final spy = await _readStageWithPopupRetry(
    cdp,
    stage: 'spy',
    read: () => _readSpySnapshot(cdp, symbol, rsiScriptIdPart),
    onDebugError: onDebugError,
    onPopup: onPopup,
  );
  if (spy.error != null || spy.snapshot == null) {
    onDebugError?.call(spy.error ?? 'spy: no snapshot');
    return Worm10ReadResult(
      error: spy.error ?? 'spy: no snapshot',
      spyBarTime: spy.snapshot?.barTime,
      reReadAfterPopup: spy.reRead,
    );
  }

  final worm = await _readStageWithPopupRetry(
    cdp,
    stage: 'worm',
    read: () => _readWormSnapshot(cdp, symbol, worm10ScriptIdPart),
    onDebugError: onDebugError,
    onPopup: onPopup,
  );
  if (worm.error != null || worm.snapshot == null) {
    onDebugError?.call(worm.error ?? 'worm: no snapshot');
    return Worm10ReadResult(
      error: worm.error ?? 'worm: no snapshot',
      spyBarTime: spy.snapshot!.barTime,
      wormBarTime: worm.snapshot?.barTime,
      reReadAfterPopup: spy.reRead || worm.reRead,
    );
  }

  final merged = mergeSequentialWorm10Snapshots(
    symbol: symbol,
    spy: spy.snapshot!,
    worm: worm.snapshot!,
  );
  final mergeError = merged.error;
  if (mergeError != null) {
    onDebugError?.call(mergeError);
    return Worm10ReadResult(
      error: mergeError,
      spyBarTime: spy.snapshot!.barTime,
      wormBarTime: worm.snapshot!.barTime,
      reReadAfterPopup: spy.reRead || worm.reRead,
    );
  }
  return Worm10ReadResult(
    check: merged.check,
    spyBarTime: spy.snapshot!.barTime,
    wormBarTime: worm.snapshot!.barTime,
    reReadAfterPopup: spy.reRead || worm.reRead,
  );
}
