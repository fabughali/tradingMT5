import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/core_storage.dart';
import '../identity/auto_managed_store.dart';
import '../identity/last_tag_store.dart';
import '../identity/paused_pair_store.dart';
import '../identity/pending_signal_store.dart';
import '../identity/retired_store.dart';
import '../identity/supertrend_pending_store.dart';
import '../identity/symbol_resolve_store.dart';
import '../identity/add_copy_request_store.dart';
import '../identity/add_copy_result_store.dart';
import '../identity/backtest_request_store.dart';
import '../identity/backtest_result_store.dart';
import '../identity/favorite_pair_store.dart';
import '../identity/ignited_pair_store.dart';
import '../identity/sl_ratchet_store.dart';
import '../models/backtest_row.dart';
import '../identity/terminate_request_store.dart';
import '../identity/trade_volume_store.dart';
import '../identity/user_trigger_store.dart';
import '../identity/unpause_check_request_store.dart';
import '../logging/app_logger.dart';
import '../models/app_config.dart';
import '../models/auto_category.dart';
import '../models/engine_status.dart';
import '../platform/engine_process.dart';
import 'windows_engine_stop.dart';

/// GUI-facing control surface — never talks to MT5 directly, only reads the
/// status file the engine writes and toggles the PAUSE/STOP/CHECKNOW/
/// AUTO_PAUSED* control files, exactly like tradingPionex's
/// EngineControlRepository.
///
/// The Dashboard table's per-row Auto/Last toggles and power icon
/// (2026-09-29 spec) go through the SAME identity-store classes the engine
/// itself uses ([AutoManagedStore]/[LastTagStore]/[TerminateRequestStore])
/// rather than duplicating JSON read/write here — both processes already
/// share [CoreStorage]'s file paths, so a plain file write from the GUI is
/// picked up by the engine on its next cycle/poll exactly like any other
/// control file (PAUSE, CHECKNOW, ...).
class EngineControlRepository {
  EngineControlRepository(this._storage)
    : _autoManaged = AutoManagedStore(_storage),
      _lastTag = LastTagStore(_storage),
      _terminateRequests = TerminateRequestStore(_storage),
      _addCopyRequests = AddCopyRequestStore(_storage),
      _addCopyResults = AddCopyResultStore(_storage),
      _backtestRequests = BacktestRequestStore(_storage),
      _backtestResults = BacktestResultStore(_storage),
      _tradeVolumes = TradeVolumeStore(_storage),
      _userTriggers = UserTriggerStore(_storage),
      _retired = RetiredStore(_storage),
      _pendingSignals = PendingSignalStore(_storage),
      _supertrendPending = SupertrendPendingStore(_storage),
      _paused = PausedPairStore(_storage),
      _ignited = IgnitedPairStore(_storage),
      _favorites = FavoritePairStore(_storage),
      _slRatchet = SlRatchetStore(_storage),
      _unpauseRequests = UnpauseCheckRequestStore(_storage),
      _symbolResolve = SymbolResolveStore(_storage),
      _logger = AppLogger(_storage);

  final CoreStorage _storage;
  final AutoManagedStore _autoManaged;
  final LastTagStore _lastTag;
  final TerminateRequestStore _terminateRequests;
  final AddCopyRequestStore _addCopyRequests;
  final AddCopyResultStore _addCopyResults;
  final BacktestRequestStore _backtestRequests;
  final BacktestResultStore _backtestResults;
  final TradeVolumeStore _tradeVolumes;
  final UserTriggerStore _userTriggers;
  final RetiredStore _retired;
  final PendingSignalStore _pendingSignals;
  final SupertrendPendingStore _supertrendPending;
  final PausedPairStore _paused;
  final IgnitedPairStore _ignited;
  final FavoritePairStore _favorites;
  final SlRatchetStore _slRatchet;
  final UnpauseCheckRequestStore _unpauseRequests;
  final SymbolResolveStore _symbolResolve;

  /// 2026-10-03, per the user: "if log did not tell you what i did in app
  /// then update/upgrade log to include everything happening auto or by
  /// user or by pc/laptop" - found live that NONE of the Dashboard's
  /// controls ever wrote anything to engine.log, since every method here
  /// was a pure file write with no audit trail; diagnosing a user-reported
  /// "I toggled X" had nothing to go on. [AppLogger] already writes to the
  /// exact same engine.log the engine itself uses (plain append-mode file
  /// writes are safe across the two separate GUI/engine processes - each
  /// log line is well under the OS's atomic-write size), so reusing it here
  /// unifies every action - automatic (engine) and manual (user, via this
  /// class) - into one single timeline instead of two disconnected ones.
  /// Every line is prefixed "[USER]" so it's visually distinct from the
  /// engine's own automatic actions at a glance.
  final AppLogger _logger;

  void _logUserAction(String message) => _logger.log('[USER] $message');

  /// Adds [tvSymbol] to the auto-managed list for the first time (2026-10-03
  /// "Start Auto Trade" flow) or re-adds a previously-retired one. Per-row
  /// pausing of an ALREADY auto-managed pair goes through [setPaused]
  /// instead (2026-10-09) - this method only ever turns Auto ON, never off;
  /// there is no longer a way to remove a base from [AutoManagedStore]
  /// short of it retiring via a Last-tagged close (see [setLastTagged]/
  /// [requestTerminate]), by the user's own explicit design: "any auto pair
  /// will be unlisted only if it is tagged last and then (either signal
  /// flipped and app terminated it while it is tagged last ON, or user
  /// pressed the power button for this pair while tagged last ON)."
  ///
  /// Turning ON also un-retires [tvSymbol] (2026-10-03, per the user: a
  /// pair picked via "Start Auto Trade" never got checked at all - found
  /// live that ETHUSDT/OPUSDT, re-added this way, sat in
  /// auto-managed-bases.json forever untouched because they were STILL in
  /// retired-pairs.json from a previous Last-tagged close weeks earlier.
  /// [EngineService._runCycle]'s main loop unconditionally skips any
  /// retired base regardless of auto-managed status - re-enabling Auto for
  /// a pair is exactly the explicit "unretire" [RetiredStore]'s own doc
  /// comment describes, so this is the one place that decision belongs).
  void setAutoManaged(String tvSymbol) {
    _autoManaged.addBase(tvSymbol);
    final wasRetired = _retired.isRetiredBase(tvSymbol);
    _retired.removeRetiredBases([tvSymbol]);
    // A pair coming back from retirement should start in the normal
    // active state, never paused (2026-10-09) - it has no running trade or
    // resting order to preserve by staying paused, unlike the usual
    // pause/resume case.
    _paused.setPaused(tvSymbol, false);
    // Drop any leftover pending-signal candidate from a PREVIOUS stint
    // under auto-management, for every category (2026-10-08, per the
    // user: "why once user add pair to auto (while technique is
    // supertrend) there is HH/LL in table >>> check adausd, shibusd" -
    // found live: a pair being un-retired/re-added kept showing its old
    // Signal Flip HH/LL candidate in the Dashboard's Close A column
    // until the engine's OWN next cycle happened to check it (itself
    // already fixed to clear the OTHER technique's leftover entry, but
    // only reactively, on that pair's own next check - which could be
    // minutes away depending on how many other pairs are ahead of it).
    // Clearing immediately here, the instant the pair is re-added,
    // means the table is correct right away instead of after an
    // unpredictable wait.
    for (final category in allAutoCategories) {
      final barKey = '${category.wireValue}|$tvSymbol';
      _pendingSignals.clear(barKey);
      _supertrendPending.clear(barKey);
    }
    _logUserAction(
      'Auto turned ON for $tvSymbol (Dashboard)'
      '${wasRetired ? ' - also un-retired (was stuck retired)' : ''}.',
    );
  }

  /// Dashboard per-row Play/Pause button (2026-10-09, per the user: "it is
  /// better to make it a play/pause button rather than a toggle, so it can
  /// show exactly the action it is doing" — replaces the old Auto toggle).
  /// Pausing NEVER removes [tvSymbol] from [AutoManagedStore] and never
  /// touches whatever it's currently doing - a running trade keeps running,
  /// a waiting pair keeps waiting, exactly as the user specified: "paused
  /// pair is still an auto pair but the current status is paused so engine
  /// will not take any action to this pair unless it is unpaused."
  /// [EngineService._runCycle] skips any paused base exactly like it
  /// already skips a retired one.
  ///
  /// Un-pausing additionally queues an immediate re-evaluation
  /// ([UnpauseCheckRequestStore]) - "if running paused pair un-paused: then
  /// a reverse checkup will occur on this pair instantly and then action
  /// according to this checkup. if waiting paused pair un-paused: then an
  /// instant checkup will be applied to match current filled calculations."
  /// Both cases are the exact same engine-side call
  /// (`immediate: true`) - see [UnpauseCheckRequestStore]'s own doc comment
  /// for why one mechanism covers both.
  void setPaused(String tvSymbol, bool paused) {
    _paused.setPaused(tvSymbol, paused);
    if (!paused) {
      _unpauseRequests.request(tvSymbol);
    }
    _logUserAction(
      '${paused ? 'Paused' : 'Resumed'} $tvSymbol (Dashboard)'
      '${paused ? '' : ' - queued an instant re-check'}.',
    );
  }

  /// Add Pair dialog (2026-10-10) — GUI side of the TradingView-existence
  /// check: writes a 'pending' entry [SymbolResolveStore] the engine drains
  /// on its next cycle via the one CDP connection it already owns. See
  /// [SymbolResolveStore]'s own doc comment for why this can't be done
  /// directly from the GUI the way the MT5-catalog check can.
  void requestSymbolResolve(String candidate) {
    _symbolResolve.request(candidate);
    _logUserAction('Requested TradingView symbol check for $candidate (Add Pair).');
  }

  /// Add Pair dialog — polls for the engine's answer to a prior
  /// [requestSymbolResolve]. Null means no request yet, or already cleared.
  SymbolResolveResult? peekSymbolResolve(String candidate) =>
      _symbolResolve.peek(candidate);

  /// Add Pair dialog — tidies up the scratch entry once shown to the user
  /// or the dialog is dismissed.
  void clearSymbolResolve(String candidate) => _symbolResolve.clear(candidate);

  /// Add Pair dialog's "Remove pair" affordance (2026-10-10, per the user:
  /// "user should have capability to add/remove pairs"). Refuses outright
  /// if [hasRunningPosition] is true - removing a mapping out from under a
  /// live position would strand it with no engine code path able to manage
  /// or close it again. Otherwise strips [tvSymbol] from config.json's
  /// `symbols` array and every per-base identity store, exactly mirroring
  /// what a natural Last-tagged retirement already does to those same
  /// stores, so a removed pair leaves no stale state behind to confuse a
  /// later re-add.
  bool removeSymbolMapping(String tvSymbol, {required bool hasRunningPosition}) {
    if (hasRunningPosition) {
      _logUserAction(
        'Remove pair refused for $tvSymbol (Add Pair) - a position is currently running.',
      );
      return false;
    }
    final json = Map<String, dynamic>.from(
      _storage.readJsonObject(_storage.configFile) ?? AppConfig.defaultConfig.toJson(),
    );
    final symbols = ((json['symbols'] as List?) ?? const [])
        .cast<Map<String, dynamic>>()
        .where(
          (s) => (s['tradingview_symbol'] as String?)?.toUpperCase() !=
              tvSymbol.toUpperCase(),
        )
        .toList();
    json['symbols'] = symbols;
    _storage.writeJson(_storage.configFile, json);

    _autoManaged.removeBase(tvSymbol);
    _paused.setPaused(tvSymbol, false);
    _retired.removeRetiredBases([tvSymbol]);
    _lastTag.setLastTagged(tvSymbol, false);
    for (final category in allAutoCategories) {
      final barKey = '${category.wireValue}|$tvSymbol';
      _pendingSignals.clear(barKey);
      _supertrendPending.clear(barKey);
    }
    _logUserAction('Removed $tvSymbol from the pair list (Add Pair).');
    return true;
  }

  /// Dashboard Last toggle — on means the CURRENT trade is the last one for
  /// this pair; off just clears that pending flag (never un-retires a pair
  /// that already retired from a previous Last-tagged close).
  void setLastTagged(String tvSymbol, bool on) {
    _lastTag.setLastTagged(tvSymbol, on);
    _logUserAction('Last ${on ? 'ON' : 'OFF'} for $tvSymbol (Dashboard).');
  }

  /// Dashboard power icon — asks the engine to terminate [tvSymbol]'s
  /// current position (if any) on its next cycle. Fire-and-forget: the
  /// engine clears the request once handled.
  void requestTerminate(String tvSymbol) {
    _terminateRequests.request(tvSymbol);
    _logUserAction('Terminate pressed for $tvSymbol (Dashboard power icon).');
  }

  /// Dashboard Multiplier column's "+" control (2026-10-15, per the user) —
  /// asks the engine to open one additional copy position on [tvSymbol]'s
  /// next cycle, mirroring the running trade's own direction/TP/volume with
  /// a tighter -$1 SL. Same fire-and-forget shape as [requestTerminate] -
  /// the engine clears the request once handled (opened, or refused with a
  /// logged reason, e.g. P&L not yet positive).
  void requestAddCopy(String tvSymbol) {
    _addCopyRequests.request(tvSymbol);
    _logUserAction('Add-copy pressed for $tvSymbol (Dashboard Multiplier column).');
  }

  /// Dashboard Multiplier column polls this after every [requestAddCopy] -
  /// non-null once the engine has a genuinely known outcome to report
  /// (2026-10-15, per the user, after a manual copy's pending order was
  /// rejected by MT5 itself for "no money" with nothing shown in the GUI
  /// beyond engine.log). `status` is `'opened'` or `'failed'`; `reason` is
  /// only present when `'failed'`. Null means nothing to show yet (or
  /// already shown/cleared) - this deliberately never fires for the
  /// ambiguous "still resting, might yet trigger" case, see
  /// [AddCopyResultStore]'s own doc comment.
  Map<String, dynamic>? peekAddCopyResult(String tvSymbol) => _addCopyResults.peek(tvSymbol);

  /// Dismisses a result once shown as a SnackBar.
  void clearAddCopyResult(String tvSymbol) => _addCopyResults.clear(tvSymbol);

  /// Polled by [addCopyResultsProvider] - every outcome currently sitting
  /// in the store, across all symbols, in one file read.
  Map<String, Map<String, dynamic>> addCopyResultsSnapshot() => _addCopyResults.peekAll();

  /// Technique Summary screen's backtester "Execute" button (2026-10-17,
  /// per the user: investment/pair/days). Fire-and-forget, same shape as
  /// every other request store here - the engine picks it up on its next
  /// cycle.
  void requestBacktest({
    required String tvSymbol,
    required String mt5Symbol,
    required double investment,
    required int days,
    required double volume,
  }) {
    _backtestRequests.request(
      tvSymbol: tvSymbol,
      mt5Symbol: mt5Symbol,
      investment: investment,
      days: days,
      volume: volume,
    );
    _logUserAction(
      'Backtest requested for $tvSymbol/$mt5Symbol ($days day(s), investment '
      '\$${investment.toStringAsFixed(2)}, volume $volume).',
    );
  }

  /// Polled while a backtest is pending/running - null means no run has
  /// ever been requested (or the result was cleared). See
  /// [BacktestResultStore.peek]'s own doc comment for the status values.
  ({String status, BacktestResult? result})? peekBacktestResult() => _backtestResults.peek();

  void clearBacktestResult() => _backtestResults.clear();

  /// Dashboard's thunder icon (2026-10-17, per the user: "add a thunder
  /// icon per each pair .. where user can ignite any waiting pair. once
  /// user ignite any pair, it will be filled and gave the priority. margin
  /// level has nothing to do with manual ignited pair"). Only meaningful
  /// for a pair with no running position yet - the icon itself is disabled
  /// in the GUI for a running row. See [IgnitedPairStore]'s own doc comment
  /// for the one-shot margin-level-bypass semantics.
  void ignitePair(String tvSymbol) {
    _ignited.ignite(tvSymbol);
    // 2026-10-20, per the user: ignite fills on the CURRENT signal without
    // waiting for a new one - queue the same instant re-check un-pausing
    // uses, so the engine evaluates this pair right away instead of at its
    // next hourly turn (see EngineService._checkOneSymbolWorm10's IGNITED
    // branch).
    _unpauseRequests.request(tvSymbol);
    _logUserAction(
      'Ignited $tvSymbol (Dashboard) - queued an instant check; it fills on its '
      'current signal regardless of margin level (once that signal\'s candle has closed).',
    );
  }

  bool isIgnited(String tvSymbol) => _ignited.isIgnited(tvSymbol);

  /// Clicking an ACTIVE (yellow) ignite cancels it (2026-10-20, per the
  /// user: "once user click on active ignite.. the ignition deactivated. if
  /// trade still not filled, then it will not be filled ... user can only
  /// unignite the waiting unfilled trades"). The thunder icon is disabled
  /// for running rows, so this only ever reaches a waiting pair; a filled
  /// ignite is already consumed by the engine. Once cleared, the pair's
  /// resting pending order (if any) is no longer exempt from the margin
  /// gate's resting-order cancellation.
  void toggleIgnite(String tvSymbol) {
    if (_ignited.isIgnited(tvSymbol)) {
      _ignited.consume(tvSymbol);
      _logUserAction(
        'Un-ignited $tvSymbol (Dashboard) - margin-level bypass cancelled; '
        'if not filled yet, it now follows the normal margin rules.',
      );
    } else {
      ignitePair(tvSymbol);
    }
  }

  /// Waiting card's star icon (2026-10-18, per the user: "add a star icon
  /// for those waiting/unfilled cards where once this icon is clicked,
  /// app will give those pairs priority in filling once margin is okay").
  /// A standing preference, not one-shot like Ignite - stays starred until
  /// unstarred, and never bypasses the margin gate: it only changes the
  /// ORDER the engine's per-cycle loop reaches waiting pairs in once
  /// margin genuinely allows an open. See [FavoritePairStore]'s own doc
  /// comment.
  void toggleFavorite(String tvSymbol, bool favorite) {
    _favorites.toggleFavorite(tvSymbol, favorite);
    _logUserAction(
      '${favorite ? 'Starred' : 'Unstarred'} $tvSymbol (Dashboard) - '
      '${favorite ? 'now prioritized' : 'no longer prioritized'} when the '
      'engine checks waiting pairs each cycle.',
    );
  }

  bool isFavorite(String tvSymbol) => _favorites.isFavorite(tvSymbol);

  /// Dashboard volume +/- (2026-10-03, per the user) — sets the target
  /// volume for [tvSymbol]'s NEXT open (fresh or recycled). Never touches a
  /// currently-running trade's own size. Only the 1H category's table row
  /// exists in the GUI today, same scope as every other per-row control
  /// here (toggleAuto/toggleLast/requestTerminate).
  void setDesiredVolume(String tvSymbol, double volume) {
    _tradeVolumes.setDesired('${AutoCategory.oneHour.wireValue}|$tvSymbol', volume);
    _logUserAction('Volume for $tvSymbol\'s next open set to $volume (Dashboard).');
  }

  /// Called when [tvSymbol] is freshly re-added via "Start Auto Trade"
  /// after having been retired (2026-10-06, per the user: "if pair volume
  /// was more than minimum... and this pair moved out of auto list
  /// (toggled last)... then once user rechoose this pair... and click on
  /// 'start auto trade', then this pair should start with minimum volume
  /// value" / "volume is reset for new auto pairs"). Wipes any leftover
  /// desired/attempt/last-applied state from its PREVIOUS life as an auto
  /// pair, so it starts clean at the broker minimum exactly like a pair
  /// that had never been traded before.
  /// User TP/SL trigger (v1.6.67): sets or clears ([trigger] null) one side
  /// ('tp'/'sl') for a running ticket or a waiting pair - see
  /// [UserTriggerStore]. The engine checks it every 5s.
  void setUserTrigger(String key, String side, UserTrigger? trigger, String label) {
    _userTriggers.setSide(key, side, trigger);
    _logUserAction(
      '${side == 'tp' ? 'Take-profit' : 'Stop-loss'} trigger for $label '
      '${trigger == null ? 'cleared' : 'set to ${trigger.describe()}'} (Dashboard).',
    );
  }

  /// Per-ticket SLL (stop-loss-lock ratchet) on/off, manual + automatic.
  /// Null defaults in engine; explicit user choice persists across restarts.
  void setSll(int ticket, bool on, {String? label}) {
    _slRatchet.setSllEnabled(ticket, on);
    _logUserAction('SLL ${on ? 'ON' : 'OFF'} for ticket $ticket${label == null ? '' : ' ($label)'} (Dashboard).');
  }

  /// Auto volume on/off for [tvSymbol]'s next open (v1.6.65, per the user).
  void setAutoVolume(String tvSymbol, bool on) {
    _tradeVolumes.setAuto('${AutoCategory.oneHour.wireValue}|$tvSymbol', on);
    _logUserAction(
      'Volume for $tvSymbol set to ${on ? 'AUTO (the app picks the size)' : 'FIXED (card volume as set)'} (Dashboard).',
    );
  }

  void resetDesiredVolume(String tvSymbol) {
    _tradeVolumes.clear('${AutoCategory.oneHour.wireValue}|$tvSymbol');
  }

  /// Unified pair-picker "Start Auto Trade" (2026-10-03, per the user) —
  /// appends [mapping] to config.json's `symbols` array if no mapping for
  /// this tvSymbol exists yet (a newly-picked crypto/forex pair the engine
  /// has never seen before). No-op if it's already there. The engine
  /// already hot-reloads this file every cycle ([EngineService._loadSymbolsFresh])
  /// so no restart is needed for the new mapping to take effect.
  void addSymbolMapping(SymbolMapping mapping) {
    final json = Map<String, dynamic>.from(
      _storage.readJsonObject(_storage.configFile) ?? AppConfig.defaultConfig.toJson(),
    );
    final symbols = ((json['symbols'] as List?) ?? const [])
        .cast<Map<String, dynamic>>()
        .toList();
    final exists = symbols.any(
      (s) => (s['tradingview_symbol'] as String?)?.toUpperCase() ==
          mapping.tradingViewSymbol.toUpperCase(),
    );
    if (exists) return;
    symbols.add(mapping.toJson());
    json['symbols'] = symbols;
    _storage.writeJson(_storage.configFile, json);
    _logUserAction(
      'New symbol mapping added: ${mapping.tradingViewSymbol} -> '
      '${mapping.mt5Symbol} (Dashboard "Start Auto Trade").',
    );
  }

  /// Settings screen "Connection Configurations" (2026-10-03, per the user:
  /// "add connection configurations section ... user can edit trading view
  /// port and ip, mt5 key ... editable fields where user can modify and
  /// save") - edits config.json's `cdp` block directly, preserving every
  /// other key. NOTE: the engine only reads `config.mt5`/`config.cdp` ONCE
  /// at its own startup (unlike `config.symbols`, which hot-reloads every
  /// cycle - see [EngineService._loadSymbolsFresh]) - a changed host/port
  /// here needs an engine restart to actually take effect, which the
  /// Settings screen must say explicitly rather than implying it's instant.
  void updateCdpConfig({required String host, required int port, required String layoutId}) {
    final json = Map<String, dynamic>.from(
      _storage.readJsonObject(_storage.configFile) ?? AppConfig.defaultConfig.toJson(),
    );
    json['cdp'] = {'host': host, 'port': port, 'layout_id': layoutId};
    _storage.writeJson(_storage.configFile, json);
    _logUserAction('TradingView connection config saved: $host:$port, layout $layoutId (Settings).');
  }

  /// Same as [updateCdpConfig] but for `config.json`'s `mt5` block
  /// (host/port only - the API key lives in `.env`, see
  /// [updateMt5ApiKey]). Same restart caveat applies.
  void updateMt5Config({required String host, required int port}) {
    final json = Map<String, dynamic>.from(
      _storage.readJsonObject(_storage.configFile) ?? AppConfig.defaultConfig.toJson(),
    );
    json['mt5'] = {'mcp_host': host, 'mcp_port': port};
    _storage.writeJson(_storage.configFile, json);
    _logUserAction('MT5 connection config saved: $host:$port (Settings).');
  }

  /// Updates `.env`'s `MT5_MCP_API_KEY` - read fresh only when the engine
  /// rebuilds its MT5 client (a failed connect, or engine restart), not on
  /// every cycle, so this also needs a restart to be guaranteed in effect.
  void updateMt5ApiKey(String apiKey) {
    _storage.updateEnvValue('MT5_MCP_API_KEY', apiKey);
    _logUserAction('MT5 API key updated (Settings).');
  }

  AppConfig get currentConfig =>
      AppConfig.fromJson(_storage.readJsonObject(_storage.configFile) ?? AppConfig.defaultConfig.toJson());

  String get currentMt5ApiKey => _storage.readEnvFile()['MT5_MCP_API_KEY'] ?? '';

  Duration get statusPollInterval => const Duration(seconds: 5);

  /// 2026-10-18, per the user, after a real incident: Power toggled off
  /// but Engine/MT5 connected/TradingView connected/RAM all stayed green
  /// on the Dashboard. Root cause: `status.json` is only ever written
  /// WHILE the engine's own loop is running (see [EngineService._writeStatus])
  /// and is never rewritten or deleted on shutdown - Power off kills the
  /// whole process via SIGTERM (see [pause]'s own doc comment), so the
  /// file just freezes at whatever it last said, typically all-green,
  /// forever, until the engine starts again. [engineRunning] (the
  /// heartbeat file, touched every single cycle and already the
  /// engine's own trusted "am I actually alive" signal used elsewhere
  /// for its GUI-closed safety net) is checked FIRST now - if the
  /// process isn't actually alive, every light reports off/unknown
  /// ([EngineStatus.disconnected]) instead of replaying a stale
  /// snapshot from whenever it last ran.
  Future<EngineStatus> status() async {
    if (!await isEngineRunning()) return EngineStatus.disconnected;
    final json = _storage.readJsonObject(_storage.statusFile);
    if (json == null) return EngineStatus.disconnected;
    return EngineStatus.fromJson(json);
  }

  /// Whether the engine OS process is genuinely alive (2026-10-20, per the
  /// user) - `engine.pid` must name a live `tradingmt5_engine` process
  /// ([isEngineProcessAlive], the same PID-reuse-safe check the engine's
  /// own single-instance lock uses). Replaces the old "heartbeat file
  /// exists" test, which a hard kill or crash defeats entirely: the file
  /// simply outlives the process (confirmed live on Windows, every single
  /// Power-off - see PRD §20), so the Dashboard kept replaying a dead
  /// engine's last status and the GUI's engine watchdog in main.dart never
  /// saw anything to restart.
  Future<bool> isEngineRunning() async {
    final pid = int.tryParse((_storage.readString(_storage.pidFile) ?? '').trim());
    if (pid == null) return false;
    return isEngineProcessAlive(pid);
  }

  /// Power — now the engine PROCESS's own on/off switch (2026-10-05, per
  /// the user: "make app closing engine instantly once power toggle off...
  /// once user toggle power on, app will launch the engine and then all
  /// cycle started"). Off asks the engine to shut down (SHUTDOWN_REQUEST,
  /// force-killed after 10s); on starts a fresh engine process, which immediately runs the full
  /// internet -> MT5 -> TradingView -> indicators sequence from scratch
  /// (see [EngineService.run] - there's no more internal PAUSE-file gate
  /// for it to sit behind). [isPowerOn] stays a plain, instant file read
  /// purely so the toggle reflects the user's INTENT the moment they click
  /// it, without waiting on a shell round-trip - [isEngineRunning]/the
  /// status poll reflect whether that intent has actually landed yet.
  bool get isPowerOn => !_storage.fileExists(_storage.pauseFile);

  /// [auto] = the app did it at launch (2026-11-13), logged as AUTO POWER
  /// instead of a [USER] click.
  Future<void> pause({String? auto}) async {
    _storage.touchFile(_storage.pauseFile);
    auto == null
        ? _logUserAction('Power turned OFF (Dashboard) — stopping the engine.')
        : _logger.log('AUTO POWER: Power OFF ($auto) — stopping any running engine.');
    await _setEngineServiceActive(false);
  }

  Future<void> resume({String? auto}) async {
    _storage.deleteFileIfExists(_storage.pauseFile);
    auto == null
        ? _logUserAction('Power turned ON (Dashboard) — starting the engine.')
        : _logger.log('AUTO POWER: Power ON ($auto) — starting the engine.');
    await _setEngineServiceActive(true);
  }

  /// Set the moment the user flips the Power switch themselves (2026-11-13):
  /// the automatic Power ON at launch then stops retrying for good.
  static bool userSwitchedPower = false;

  /// Windows only (2026-11-13): Power spawns/stops the engine process itself.
  Future<void> _setEngineServiceActive(bool active) =>
      active ? _startEngineWindows() : _stopEngineWindows();

  /// Power directly spawns/kills the engine PROCESS itself. The
  /// engine exe is expected to sit right next to the GUI's own exe (the
  /// installer/CI build ships both in the same folder) - [_enginePath]
  /// resolves that relative to [Platform.resolvedExecutable] rather than
  /// hardcoding an absolute install path.
  String get _enginePath {
    final dir = p.dirname(Platform.resolvedExecutable);
    return p.join(dir, 'tradingmt5_engine.exe');
  }

  Future<void> _startEngineWindows() async {
    try {
      await Process.start(_enginePath, const [], mode: ProcessStartMode.detached);
    } catch (e) {
      _logger.log('Failed to start the engine process: $e', level: 'ERROR');
    }
  }

  /// Graceful-then-forceful stop - see [WindowsEngineStopper]'s own doc
  /// comment (2026-10-20). Replaces a 2s wait followed by a bare
  /// `taskkill /F`: that wait was for a PAUSE-file self-stop the engine
  /// stopped implementing on 2026-10-05, and the hard kill never let the
  /// engine delete its own pid/heartbeat files.
  Future<void> _stopEngineWindows() async {
    final outcome = await WindowsEngineStopper(
      storage: _storage,
      isAlive: isEngineProcessAlive,
      forceKill: (pid) async {
        final result = await Process.run('taskkill', ['/F', '/PID', '$pid']);
        if (result.exitCode != 0) {
          _logger.log(
            'taskkill /F /PID $pid exited ${result.exitCode}: ${result.stderr}',
            level: 'ERROR',
          );
        }
      },
      log: (message, {String level = 'INFO'}) => _logger.log(message, level: level),
    ).stop();
    _logger.log('Engine stop (Windows): ${outcome.name}.');
  }

  void stop() {
    _storage.touchFile(_storage.stopFile);
    _logUserAction('Stop pressed (Dashboard).');
  }

  void checkNow() {
    _storage.touchFile(_storage.checknowFile);
    _logUserAction('Check-now pressed (Dashboard).');
  }

  /// Auto — independent of Power: engine keeps running/connecting, just
  /// skips the auto-category checkup loop while off.
  bool get isAutoOn => !_storage.fileExists(_storage.autoPausedFile);
  void pauseAuto() {
    _storage.touchFile(_storage.autoPausedFile);
    _logUserAction('Auto (global) turned OFF (Dashboard).');
  }

  void resumeAuto() {
    _storage.deleteFileIfExists(_storage.autoPausedFile);
    _logUserAction('Auto (global) turned ON (Dashboard).');
  }

  /// Per-category Auto — lets one category (e.g. 3m) be paused while
  /// others keep running, independent of the global Auto toggle.
  bool isCategoryOn(AutoCategory category) =>
      !_storage.fileExists(_storage.autoCategoryPausedFileFor(category));
  void pauseCategory(AutoCategory category) {
    _storage.touchFile(_storage.autoCategoryPausedFileFor(category));
    _logUserAction('Auto turned OFF for category ${category.wireValue} (Dashboard).');
  }

  void resumeCategory(AutoCategory category) {
    _storage.deleteFileIfExists(_storage.autoCategoryPausedFileFor(category));
    _logUserAction('Auto turned ON for category ${category.wireValue} (Dashboard).');
  }
}
