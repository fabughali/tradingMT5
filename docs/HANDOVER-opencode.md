# TradingMT5 - Handover to opencode (written 2026-11-28, app v1.6.85+133)

You are taking over watching and, when the user asks, changing a LIVE, REAL-MONEY
algorithmic trading app. Every change you make can open or close real trades.
Verify everything; never guess. Read this whole file before doing anything.

---------------------------------------------------------------------------------
## 0. Read these first (in this order)

1. `D:\tradingMT5\app\CLAUDE.md` - the durable project rules, Windows operations,
   decisions that must not be re-litigated, how the user works. Treat it as binding.
2. `D:\tradingMT5\app\PRD.md` - the full product spec. Section **§20 "Development
   history and changelog"** has a dated entry for every release with the user's own
   words and the reason. Read at least the entries from v1.6.60 to v1.6.85.
   Section §14.8 = TradingView sync protocol with TradingPionex.
3. This file.
4. Code you will touch most (see §5).

---------------------------------------------------------------------------------
## 1. What the app is

- Flutter **Windows desktop** app (GUI) + a separate **engine** process.
- The engine reads signals from **TradingView Desktop** (via Chrome DevTools Protocol,
  CDP, port 9222) and trades on **MetaTrader 5** through MT5's built-in MCP server
  (HTTP, 127.0.0.1:22346, bearer key in `.env`).
- Broker: Equiti Brokerage Seychelles, MT5 login `1013734072`, hedging account,
  symbols like `BTCUSD.lv`. TradingView symbols like `BINANCE:BTCUSDT`.
- 30 symbols configured (crypto pairs), all on the 1H category.
- Windows ONLY (Linux code removed v1.6.77; the old Linux box must NEVER run the engine
  again - two engines on one account is a real-money risk).
- Another app, **TradingPionex**, runs on the same PC and SHARES the same TradingView
  (port 9222). Each app owns one chart tab, tagged in `sessionStorage.tvTabOwner`
  = `tradingmt5` / `tradingpionex`.

---------------------------------------------------------------------------------
## 2. Locations

| What | Where |
|---|---|
| Repo (source) | `D:\tradingMT5\app` (git, branch `main`) |
| GitHub | `https://github.com/fabughali/tradingMT5.git` |
| CI | `.github/workflows/windows-build.yml` - every push to `main` builds and publishes a GitHub release `vX.Y.Z` with `TradingMT5-Setup-X.Y.Z+B.exe` and `TradingMT5-Windows-X.Y.Z+B.zip` |
| Installed app | `C:\Users\DELL\AppData\Local\Programs\TradingMT5\` (`trading_mt5.exe` GUI, `tradingmt5_engine.exe` engine, `data\app.so`) |
| Data dir | `C:\Users\DELL\.tradingmt5\` (`config.json`, `.env` with `MT5_MCP_API_KEY` - NEVER print it) |
| Engine log | `C:\Users\DELL\.tradingmt5\logs\engine.log` (rotated `engine.<time>.log`) |
| Status | `logs\status.json` (`running`, `connected`, `health`, `last_cycle_at` local time), `logs\engine.pid`, `logs\heartbeat`, `logs\gui-heartbeat` |
| Power-off intent | `C:\Users\DELL\.tradingmt5\PAUSE` exists = Power OFF |
| Trade history (app) | `logs\bot-history.jsonl` |
| TradingView sync | `C:\Users\DELL\.tvsync\` (heartbeats, `tv.lock`, `requests\`) |
| Backups | `D:\tradingMT5\backups\app-v<ver>-<yyyy-MM-dd_HH-mm-ss>` (never delete) |
| MT5 | `C:\Program Files\MetaTrader 5\terminal64.exe` |
| TradingView | Microsoft Store build, started by the engine with `--remote-debugging-port=9222` |
| Flutter | `%USERPROFILE%\develop\flutter` (stable 3.47.7 / Dart 3.13.5) |
| gh CLI | authenticated as the repo owner |

---------------------------------------------------------------------------------
## 3. Absolute safety rules (from real incidents)

1. **Never start a second GUI** and never launch the GUI from your own shell/agent
   process tree. A stray second GUI forced Power off with positions open (2026-10-20);
   a GUI started from an agent shell died when the agent app updated (GUI + engine down
   ~37 h). After installing, start it detached:
   `Start-Process explorer.exe -ArgumentList "`"$env:LOCALAPPDATA\Programs\TradingMT5\trading_mt5.exe`""`
2. **Never click Power, never kill the engine with taskkill.** Ask the user to switch
   Power off/on. Install only when the user confirms Power is OFF (check: no
   `tradingmt5_engine.exe` process and `PAUSE` exists).
3. **Every GUI start is a trading event**: the GUI auto-powers ON and the engine runs a
   reverse-check sweep over all pairs and open trades (may open/flip trades).
4. **Never kill TradingView by name.** Never touch, close, navigate, reload or front
   TradingPionex's tab. Never use `/json/new`, `Target.*`, `Page.navigate`, `window.open`.
5. **Never place, close or cancel trades/orders yourself.** The user's rule: "i want
   app to take the action not you". You may READ MT5/TradingView (read-only probes
   below). If something is wrong, fix the APP so it acts.
6. **"dont create any subjective rules" / "make everything general and applied on
   all"** - every rule must apply to all pairs/orders/popups, never a one-off special
   case for a symbol.
7. **Never print secrets** (MCP key, tokens). Never put user data in URLs.
8. Do not change the Hybrid per-timeframe reading (`worm10_decision.dart`) unless the
   user explicitly asks.
9. Confirm before destructive actions (deleting backups, force-push, etc.).

---------------------------------------------------------------------------------
## 4. How it trades (current behaviour, v1.6.85)

### 4.1 Hybrid Decision (the only technique)
- Indicators on our TradingView chart (Heikin Ashi): **worm_10_26**
  (`USER;125eec083a7d45479dac940b5af76dc7`) + **spy_9_26**
  (`USER;f40c0a529f954b648be8f2b530d43d3f`), loaded through the chart API
  (`insertStudy`), never through dialogs.
- Per timeframe, events (`deriveWorm10Events` in `worm10_decision.dart`):
  - `BUY_OPEN1` (LL + Supertrend short + RSI blue/purple), `SELL_OPEN1` (HH + Supertrend
    long + RSI green/yellow), `ZIGZAG_BUY`, `ZIGZAG_SELL`.
  - A timeframe's direction = replay: start at latest OPEN1, walk later events forward
    (opposite = flip, same side = update).

### 4.2 1H / 1D / 1W vote (v1.6.83, `lib/data/engine/hybrid_vote.dart`)
- 1H gives the direction. Score = 20 (1H) + 30 if 1D agrees + 50 if 1W agrees.
- Act only if score >= 50 in 1H's direction (= 1H agrees with 1D or 1W).
  L/L/S = 50 act; L/S/L = 70 act; L/S/S = 20 nothing (never a short).
- Below 50: nothing opens, a running trade is left alone. Closes/flips follow the vote.
- No waiting for a new signal: every check acts on the current state (flat -> open,
  wrong side -> close + open, same side -> keep; a genuinely NEW same-side OPEN1
  swing recycles).
- 1H: a signal counts once it survived one extra candle (immediate checks / ignite:
  once its own candle closed). 1D/1W: closed candles only. Bars are cut at that limit
  BEFORE deriving events (`truncateWorm10Check`).
- Missing 1D/1W reading (no LL/HH) = pair BLOCKED.
- 1D/1W readings cached 1 h per pair. A full sweep is ~50 s per pair (~25 min for all).
- Log lines: `HYBRID VOTE 1H .. / 1D .. / 1W .. = N% .. -> act|below 50%|blocked`,
  `worm10 1D LONG (from ...)`, `HYBRID VOTE - opening BUY|SELL (...)`.
- Waiting pairs show the reason "Hybrid vote: ..." on the Dashboard.

### 4.3 Risk / sizing (unchanged by the vote)
- Margin floor **150%**: a new trade is not sent if the projected margin level after
  it (counting resting orders) is <= 150% (`_marginFloorBlockReason`).
- v1.6.85: every 30 s each resting app order gets the same test; one that alone would
  breach 150% is cancelled by the app (`MARGIN FLOOR: cancelled resting pending order`).
  Ignited pairs and manual copies are exempt.
- If the live margin level <= 150%: new opens blocked and resting app orders cancelled.
- Broker stops out around ~104% margin; the app never closes losers itself.
- Auto volume (per-pair Auto checkbox): sizes from margin room above 150% shared by
  30-day dollar ranking. Fixed = card volume.
- SLL (dollar ladder, profit only): +$5 locks +$2, +$10 -> +$5, +$15 -> +$10 ...;
  `SLL heartbeat` line shows sweep cadence.
- Equiti often rejects market orders with "Invalid fill" -> the app retries as an
  immediate-trigger pending order (normal).
- Ignite (thunder icon): one-shot margin bypass for a waiting pair, still needs the vote.

### 4.4 TradingView handling
- Chart DATA check before every read (`setChartView`): series loaded, symbol matches,
  bar spacing = resolution. Never weaken this.
- Settle after a switch: two non-empty reads 2 s apart must agree, else
  "never stabilized" and the cycle is skipped.
- Stuck feed watchdog: 3 failed chart loads in a row -> reload our own tab (owner check
  + `tv.lock`); after 2 reloads without a good load -> restart TradingView (capped).
- v1.6.84: 3 pairs in a row with EMPTY/unstable indicator data -> close popups, reload
  our tab; after 2 such reloads -> restart TradingView. (2026-11-28 13:26-15:59Z every
  read was empty for 2.5 h: TradingView's "Your script exceeded your plan's time limit"
  - free plan compute limit.)
- v1.6.83/84 popups (`lib/data/tradingview/popups.dart`): presses only the X of any
  dialog / ad toast / floating offer card on OUR tab - at connect, before indicators
  load, at every pair check, after every pair/timeframe switch. Logged `TV POPUP:`.
- tvsync with TradingPionex (`lib/data/tvsync/tv_sync.dart`, PRD §14.8): keep the
  protocol identical on both sides; change both apps together.

---------------------------------------------------------------------------------
## 5. Code map

| File | Role |
|---|---|
| `lib/main.dart` | GUI entry, auto Power-on at launch, tray icon, watchdogs |
| `bin/engine.dart` | engine entry |
| `lib/data/engine/engine_service.dart` | the engine (~6.7k lines): main loop, `_checkOneSymbolWorm10` (per-pair decision), `_higherTimeframeState` (1D/1W), `_noteVote`, `_noteChartView`, `_noteIndicatorData`, `_maybeRefreshMarginGate`, `_cancelRestingOrdersOverFloor`, `_marginFloorBlockReason`, `_openPosition`, `_closePosition`, SLL, audit |
| `lib/data/engine/worm10_decision.dart` | per-timeframe Hybrid events + transitions (do not change unless asked) |
| `lib/data/engine/hybrid_vote.dart` | 20/30/50 vote, replay, closed-candle cut, new-swing check |
| `lib/data/risk/risk_gate.dart` | margin gate, `projectedMarginLevel` |
| `lib/data/tradingview/cdp_client.dart` | CDP, own-tab selection/tagging, tab opening (real clicks) |
| `lib/data/tradingview/chart_state.dart` | `setChartView` + data check, history extension |
| `lib/data/tradingview/enforce.dart` | indicator loading via chart API |
| `lib/data/tradingview/signals_reader.dart` | reads worm_10_26/spy_9_26 plot data |
| `lib/data/tradingview/popups.dart` | popup find/close |
| `lib/data/tvsync/tv_sync.dart` | shared lock/heartbeat with TradingPionex |
| `lib/screens/app/*.dart`, `lib/widgets/*` | Dashboard, History, Logs, Settings |
| `windows_installer/tradingmt5.iss` | Inno Setup (Startup-folder shortcut) |
| `test/*.dart` | 236 unit tests (vote, decision, risk statics, SLL ladder, tvsync, popups-free) |

---------------------------------------------------------------------------------
## 6. Watching (read-only)

PowerShell:
```powershell
tasklist /FI "IMAGENAME eq tradingmt5_engine.exe"
Get-Content "$env:USERPROFILE\.tradingmt5\logs\engine.pid"
Get-Content "$env:USERPROFILE\.tradingmt5\logs\status.json"
Test-Path   "$env:USERPROFILE\.tradingmt5\PAUSE"        # True = Power OFF
Get-Content "$env:USERPROFILE\.tradingmt5\logs\engine.log" -Tail 80
(Get-Item "$env:LOCALAPPDATA\Programs\TradingMT5\trading_mt5.exe").VersionInfo.FileVersion
```
- Do NOT judge liveness from the `heartbeat` file time (a sweep can take 25+ min).
  Use the PID + `status.json` + log tail.
- Grep the log with `grep -a` (it has binary bytes). Log lines are UTC.

Useful log searches (Git Bash):
```bash
L="$USERPROFILE/.tradingmt5/logs/engine.log"
grep -a "HYBRID VOTE" "$L" | tail -30
grep -a -E "opening (BUY|SELL)|Closed automatically|recycl" "$L" | tail -20
grep -a -E "MARGIN (GATE|FLOOR)|risk gate blocked" "$L" | tail -20
grep -a -E "TV POPUP|WATCHDOG|never stabilized|not calculated yet" "$L" | tail -30
grep -a "SLL heartbeat" "$L" | tail -5
grep -a -E "\[(ERROR|CRITICAL)\]" "$L" | sed -E 's/^\[[^]]*\] //' | cut -c1-120 | sort | uniq -c | sort -rn | head
```

### Read-only MT5 probe (save as a script OUTSIDE the repo, e.g. %TEMP%\probe\mcp_ro.mjs)
Only read tools are allowed in it. Never print the key.
```js
// node mcp_ro.mjs get_trading_open_positions | get_trading_account_info | get_trading_history_positions '{"datetime_from":"2026-11-28T00:00:00"}'
import fs from 'fs';
const home = process.env.USERPROFILE + '/.tradingmt5/';
const env = Object.fromEntries(fs.readFileSync(home + '.env', 'utf8').split(/\r?\n/).filter(l => l.includes('=')).map(l => [l.slice(0, l.indexOf('=')).trim(), l.slice(l.indexOf('=') + 1).trim()]));
const cfg = JSON.parse(fs.readFileSync(home + 'config.json', 'utf8'));
const url = `http://${cfg.mt5?.mcp_host ?? '127.0.0.1'}:${cfg.mt5?.mcp_port}/mcp`;
const h = { Authorization: 'Bearer ' + env.MT5_MCP_API_KEY, 'Content-Type': 'application/json', Accept: 'application/json, text/event-stream', 'MCP-Protocol-Version': '2025-06-18' };
const allowed = ['get_trading_open_positions', 'get_trading_account_info', 'get_trading_history_positions'];
const tool = process.argv[2];
if (!allowed.includes(tool)) { console.log('read-only tools only'); process.exit(1); }
let r = await fetch(url, { method: 'POST', headers: h, body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'initialize', params: { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'probe_ro', version: '0' } } }) });
h['Mcp-Session-Id'] = r.headers.get('mcp-session-id');
await fetch(url, { method: 'POST', headers: h, body: JSON.stringify({ jsonrpc: '2.0', method: 'notifications/initialized', params: {} }) });
r = await fetch(url, { method: 'POST', headers: h, body: JSON.stringify({ jsonrpc: '2.0', id: 2, method: 'tools/call', params: { name: tool, arguments: JSON.parse(process.argv[3] ?? '{}') } }) });
const j = await r.json();
console.log(j.result?.content?.[0]?.text ?? JSON.stringify(j).slice(0, 400));
```
Notes: account info is under `.account` (balance, equity, margin; margin level =
equity/margin*100). Open positions have `positions[]` and resting `orders[]`.
`create_time` is MT5 SERVER time (about UTC+2), not UTC.

### Read-only TradingView probe (OUR tab only)
```js
// node tv_ro.mjs "<js expression>"  - evaluates ONLY on the tab tagged tradingmt5
const expr = process.argv[2];
const list = await (await fetch('http://127.0.0.1:9222/json/list')).json();
function ev(ws, e) { return new Promise((res, rej) => { const s = new WebSocket(ws); const t = setTimeout(() => { s.close(); rej('timeout'); }, 15000);
  s.onopen = () => s.send(JSON.stringify({ id: 1, method: 'Runtime.evaluate', params: { expression: e, returnByValue: true, awaitPromise: true } }));
  s.onmessage = m => { const j = JSON.parse(m.data); if (j.id === 1) { clearTimeout(t); s.close(); res(j.result?.result?.value); } }; s.onerror = x => rej(String(x)); }); }
for (const t of list.filter(t => t.type === 'page' && /tradingview\.com\/chart/.test(t.url))) {
  const owner = await ev(t.webSocketDebuggerUrl, 'sessionStorage.getItem("tvTabOwner")').catch(e => 'err');
  console.log(t.id.slice(0, 8), owner);
  if (owner === 'tradingmt5') console.log(await ev(t.webSocketDebuggerUrl, expr));
}
```
Only read with it (e.g. what popups are visible). Do not drive the chart while the
engine runs - the engine owns the tab.

---------------------------------------------------------------------------------
## 7. Changing the app - release procedure (non-negotiable)

1. Investigate from the log/code first; quote real log lines. No guessing.
2. Make the change general (all pairs/orders), with a pure function + unit test where
   possible.
3. Bump `version:` in `pubspec.yaml` BEFORE building (e.g. 1.6.85+133 -> 1.6.86+134).
4. `flutter analyze lib` (no errors/warnings) and `flutter test` (all green).
   Newer Flutter rewrites `pubspec.lock` and `analysis_options.yaml` on `pub get`:
   `git restore analysis_options.yaml pubspec.lock` before committing.
5. Add a dated PRD §20 entry right after the heading `## 20. Development history and
   changelog` (newest first): what, why, the user's own words. Update CLAUDE.md if a
   rule/decision changed.
6. Commit (message explains the why), push to `origin main`.
7. Wait for CI green (`gh run list`, `gh run view <id>`); the release must have the
   `.exe` and `.zip`. NOTE: any later push (even docs-only) rebuilds and REPLACES the
   same version's assets - always verify against the digests at install time.
8. Download assets (`gh release download vX.Y.Z -D <dir>`), check sha256 against
   `gh release view vX.Y.Z --json assets -q '.assets[]|.name+" "+.digest'`.
9. Ask the user to switch Power OFF; verify (no engine process, `PAUSE` exists).
10. Install silently:
    `Start-Process <Setup.exe> -ArgumentList '/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/CLOSEAPPLICATIONS' -Wait`
11. Verify installed `FileVersion` and sha256 of `trading_mt5.exe`,
    `tradingmt5_engine.exe`, `data\app.so` against the unzipped release zip.
12. Start the GUI detached via explorer (rule 3.1). It auto-powers on. Confirm
    `status.json` and watch the log (first sweep ~25 min).
13. Report to the user briefly and only verified facts.

Backups: only when the user asks - full robocopy of `D:\tradingMT5\app` to
`D:\tradingMT5\backups\app-v<version>-<yyyy-MM-dd_HH-mm-ss>` with `.backup-info.txt`
(commit, version, time), verify file count/bytes, never delete old backups.

---------------------------------------------------------------------------------
## 8. Current state (2026-11-28 ~18:20Z)

- Installed: **v1.6.85+133** (hashes verified). Engine running, Power ON, TradingView
  connected, our tab `E003694D...` tagged `tradingmt5`.
- Account: balance ~$14.84, equity ~$14.1, margin ~$2.05 (~690%). Stop-out happened
  2026-11-20 17:18Z (ALGO/AVAX/ICP) before the user's deposit.
- Open: GALAUSD.lv SELL 4000, AVAXUSD.lv BUY 0.3. The v1.6.85 rule cancelled a TRX
  buy-stop (100 TRX ~ $30) at 18:17:58Z that had blocked every new trade.
- First votes after v1.6.84 install: ATOM L/L/L act BUY, ALGO S/L/S act SELL (both had
  been held only by the TRX order), many pairs S/L/L = 20% (no action), DOT blocked
  (no 1W LL/HH).
- Most 1D readings start from the same daily bar (BUY_OPEN1@1795219200 = 2026-11-21,
  the low after the 11-20 crash); 1W anchors differ per pair. Looks market-wide; keep
  an eye on it.

## 9. Open issues / things to watch

1. **TradingView free-plan script time limit** ("Your script exceeded your plan's time
   limit"): stops worm_10_26 from calculating -> empty data on all pairs. v1.6.84 now
   reloads/restarts on it. The 1D/1W reads and history extensions add compute load -
   watch how often `TRADINGVIEW WATCHDOG: indicator data empty` fires.
2. Sweep length (3 chart reads per pair). Watch `SLL heartbeat ... longest gap`.
3. "never stabilized" skips after symbol switches happen regularly; each one is a safe
   skip. Only a long unbroken run is a problem.
4. Known gaps: `RiskGate.gate()` (stateful) has no unit tests; GUI uses ~66-71% CPU.
5. The Windows PC is on an Insider build (has auto-rebooted before) - after a reboot the
   GUI starts from the Startup folder and auto-powers on.
6. TradingPionex should get the same vote/popup/watchdog/resting-order changes; the
   prompt is in `docs/prompt-tradingpionex-2026-11-28.md` (the user pastes it there).
7. Earlier user request NOT built (they interrupted it; don't do it unless re-asked):
   an SLL redesign ("at P&L 200% reduce extra margin ...; P&L $50 -> SL +$40, $60+ ->
   current - $10; every 5 sec").

## 10. How the user works

- Very terse, many typos; answer the actual question in a few lines. Simple language.
- Hates guessing: "i dont like guessing .. investigate". Verify with logs, hashes,
  CI, live reads before claiming anything.
- Wants the APP to act, not you. No manual trades/cancels.
- Wants general rules, never per-symbol special cases.
- Every fix ships as a versioned release (CI + verified install), not a local change.
- Asks to "keep watching": report opens/closes/margin/errors briefly per window.
- Shares TradingView with TradingPionex - never disturb its tab.
