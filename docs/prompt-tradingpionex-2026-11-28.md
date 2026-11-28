TradingMT5 shipped two changes on 2026-11-28 (v1.6.83 / v1.6.84). Please apply the same to TradingPionex. Read your own code first and verify every claim against it and against live TradingView before shipping. Do not guess.

HARD RULES (shared TradingView on port 9222):
- Only ever act on YOUR OWN tagged chart tab (sessionStorage tvTabOwner = "tradingpionex"). Never touch, close, navigate, reload or bring to front TradingMT5's tab ("tradingmt5").
- Never kill TradingView by name. Keep the %USERPROFILE%\.tvsync\ protocol (heartbeat, tv.lock, requests) exactly as it is now.

PART 1 - Decision technique: 1H / 1D / 1W vote (20% / 30% / 50%)
User's words: "apply 20% decision on 1h reading and 30% on 1D reading and 50% on 1w reading ... app will take final decision from 1H ... if the value is less than 50% then app should not start/stop this trade".

1. Read the SAME existing decision technique (unchanged) on three timeframes: 1H, 1D, 1W.
2. Each timeframe's reading = its CURRENT direction, replayed like the reverse check: start at the latest LL/HH entry event (OPEN1), then walk every later event forward (opposite signal flips, same-side signal is only an update).
3. Score in 1H's direction: 20 (1H) + 30 if 1D agrees with 1H + 50 if 1W agrees with 1H.
   - Act only if the score is >= 50, always in 1H's direction. So the rule is: trade only when 1H agrees with 1D or with 1W.
   - L/L/L = 100 act LONG. L/L/S = 50 act LONG. L/S/L = 70 act LONG. L/S/S = 20 do nothing, and never a short. Shorts are the mirror.
4. Below 50%: open nothing, and leave a running trade alone (no close, no flip). Closes and flips also follow the vote.
5. No waiting for a new signal. Every check acts on the current state:
   - nothing running + vote -> open;
   - running on the wrong side + vote -> close and open the vote side;
   - running on the right side -> keep it.
   - Example: the user deposits money, the margin allows trades, and the pairs open on their current state right away.
   - Every app start / Power-on runs this as a reverse check over all pairs and open trades.
6. Recycle (close and reopen on the same side) only on a genuinely NEW same-side OPEN1 swing. A swing that keeps going moves its collapsed OPEN1 one bar forward each candle, and that must NOT recycle.
7. Closed candles:
   - 1H keeps its current rule (a signal counts once it has survived one extra candle; on an immediate/reverse check, once its own candle has closed).
   - 1D and 1W count ONLY candles that have closed, with no extra wait.
   - IMPORTANT: cut the raw bars (zigzag tags, Supertrend signals, RSI zones) at that time limit BEFORE deriving events. If you derive first and then drop the forming bar, a whole swing that already qualified on its closed bars disappears, because an OPEN1 run collapses to its last (forming) bar.
8. Missing reading: if 1D or 1W shows no LL/HH at all (even after asking TradingView for more history), the pair is BLOCKED (no action).
9. Ignite / any manual bypass still needs the vote (>= 50%). Its margin bypass stays as it is.
10. Every 1D/1W read needs its own chart switch, with the full data check (symbol, series loaded, bar spacing = the resolution) and the settle wait (two non-empty reads that agree). Cache 1D/1W per pair for 1 hour so a sweep isn't 3x slower. Never cache a failed read.
11. Volume sizing and the profit/stop-loss ladder stay exactly as they are.
12. Write the vote as pure functions with unit tests: the full truth table, missing readings, the replay, the closed-candle cut (through the real event derivation), and new swing vs same swing. Show the dashboard reason when a waiting pair is held by the vote (e.g. "1H LONG / 1D SHORT / 1W SHORT = 20% LONG -> below 50%").

PART 2 - TradingView offer popups (close them; check for them)
User: "trading view can have some offer dialogs where it may affect the loading of indicators ... app should close those dialogs by pressing the X ... once app shift from one pair to another pair, app should close all those dialogs ... app should be able to check if those dialogs appeared or not". Make it general: all popups, all pairs.

Seen live in the DOM on 2026-11-28 (class names carry build hashes, so match prefixes only):
- Modal dialog, e.g. data-name="gopro": "Get results from more complex scripts - Your script exceeded your plan's time limit for making calculations". X = button[aria-label="Close"].
  -> General rule: any visible [class*="dialog-"], [role="dialog"] or [data-dialog-name] with a button whose aria-label matches /close/i or whose class starts with "close-".
- Ad toast in the chart toast list (section[class*="toastList-"] ... div.toast-*): "Multiple charts per tab". X = the BUTTON inside [class*="closeButtonWrapper-"]. A scripted click on the wrapper DIV does nothing; click the button.
- Floating card attached to the page body: "Get AI Copilot at 60% off". X = button[class*="closeButton-"] that is NOT inside [class*="layout__area"], [data-name="legend"], .chart-container, the toast list or a dialog. Never click legend/watchlist remove buttons.

How:
- Press ONLY the X, never an offer button.
- Scripted element.click() first, re-check after ~0.7 s, then a real mouse click (CDP Input.dispatchMouseEvent on YOUR tab only) for any popup that is still there. Up to 3 rounds.
- Log every popup found and every one still open.
- When to run: right after TradingView connects and before anything is checked; before loading indicators; at the start of every pair check; after every pair/timeframe switch.
- Verified in TradingMT5: all three found at the X the user circled and closed.

PART 3 - Empty indicator data watchdog
On 2026-11-28 13:26-15:59Z every TradingMT5 read of worm_10_26 came back EMPTY for about 2.5 h while the chart itself loaded fine. The chart-load watchdog never fired. The "script exceeded your plan's time limit" dialog was showing, and it came back minutes after being closed.
- Add: empty or unstable indicator data on 3 pairs in a row -> close popups, then reload your own tab (owner check + tv.lock reload_own_tab).
- After 2 such reloads still empty -> restart TradingView (tv.lock restart_tradingview, existing cap).
- Any good read resets the count.

Release it the TradingPionex way (version bump, tests, changelog with the user's words, CI, install with Power off) and report what you verified live.
