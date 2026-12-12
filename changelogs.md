# Changelog

Batch 300 and later, newest first. Batches 299 and earlier are archived - see the pointer table at the bottom
of this file. `RUNS_AND_GAINS.md` holds the consolidated measured record; `REMAINING_WORK.md` holds what is open.

## [Unreleased] - 2026-12-11 (forex, one strategy at a time)

Each strategy alone on EURUSD, AUDUSD, GBPUSD, USDJPY, GBPJPY, USDCHF, `Model=1`, $10,000, floor 0.50, current
defaults (`fxs-jul` 07.06-08.03, `fxs-aug` 08.03-08.31). Net / PF; `*` = the 10% basket stop cut the run short.

| strategy | July | August |
|---|---|---|
| Asian Range Break | -702 / 0.48 | -349 / 0.60 |
| Daily Level Breakout | -436 / 0.77 | -567 / 0.68 |
| Donchian Breakout | -528 / 0.75 | -772 / 0.64 |
| EMA Ribbon Pullback | -907 / 0.47 * | -539 / 0.73 |
| FVG Scalper | -1018 / 0.61 * | -898 / 0.66 * |
| ICT Structure Shift | -832 / 0.71 * | -570 / 0.60 * |
| Volatility Breakout | -1000 / 0.63 * | -750 / 0.70 * |
| Volatility Trend Pullback | -940 / 0.59 * | -161 / 0.95 |
| Liquidity Sweep | (see below) | -988 / 0.36 * |
| Turtle Soup | (see below) | -843 / 0.61 * |
| Opening Range Breakout | (see below) | -300 / 0.88 |

Not rerun alone; forex trades taken from the 14-symbol single-strategy runs (net, July / August): Breaker Block
-350 / -31, Candlestick -25 / -171, Range Compression -166 / +107, Opening Range Breakout -302 (July), Turtle Soup
-449 (July), Liquidity Sweep -980 (July). Strategies with very few forex trades were not tested.

- No strategy tested showed a forex gain in both months. Asian Range Break, positive in three earlier windows
  (which partly produced the idea), lost in both (also on EURUSD, GBPUSD and USDJPY alone: -301 / -344). **The forex allowlist lead did not hold.**
- Over the 4,588 forex-only trades: take profit 4% (avg +42), stop in profit 43% (avg +9.5), full stop 45%
  (avg -18.9), closed by EA 8% (avg -3.6). See the exit test below.

**Exit test**, Full EA, the six forex pairs only (`fxexit-def|off|atr-jul|aug`): current exits, no breakeven or
trailing (`InpEnablePositionLifecycleManager=false`), and ATR exits (`InpLifecycleAtr*Mult` 1.5/3.0/1.5).
Net / PF, whole window:

| window | current | no breakeven/trail | ATR 1.5/3.0/1.5 |
|---|---|---|---|
| July | -654 / 0.66 | -583 / 0.68 | -696 / 0.69 |
| August | -908 / 0.66 | -850 / 0.53 | -843 / 0.70 |

All six runs tripped the 10% basket stop (07-15 to 07-17, 08-14 to 08-20). **Breakeven/trailing is not shown to be
the cause.** Also measured on the 926 orders of the two current-exit runs: median stop 6.5 pips, spread 11% of the
stop (mean 12%), median target 2.0x stop. 224 positions were closed by the signal-reversal exit (net -878, 25
winners).

**Signal-reversal exit off** (`InpEnableSignalReversalExit=false`, `fxexit-norev-jul|aug`), against the current-exit
runs above. Net / PF, whole window: July -654 / 0.66 -> -674 / 0.69; August -908 / 0.66 -> -741 / 0.80. Over the days
both were trading: July -654 -> -588, August -901 -> -430. Still losing, and both runs still tripped the basket stop.
Mixed, so the default is unchanged; the effect on synthetic symbols was not measured.

Noted while reviewing, not fixed:
- `SRTradingStrategies.mqh:140` awards the EMA alignment points for either trend direction (S/R is off by default).
- `PosLifecyclePyramid.mqh` sends added layers with no stop loss or target; the send checks would refuse them.
  Pyramiding is off.
- The ranging-regime breakeven asks for a stop at its own trigger price, so `ModifyPosition` refuses until price
  moves further (5,720 refusals in `full1-aug14`; 668 positions, 128 of which closed at a loss). Cost not measured.

## [Unreleased] - 2026-12-11 (three defaults switched on)

`InpFitLotToApprovedRisk`, `InpBreakerFirstRetestOnly` and `InpCandleThreeBarOnly` now default to **true**, at the
user's request after the combined full-EA test below. Set any of them to `false` for the previous behaviour. The
other five revised entry rules stay off. This reduced losses and drawdown in the two tested months; it did not show
the EA to be profitable. Earlier runs in this file that name no value for these inputs ran with them off.

- No saved chart or tester profile on this machine held the old values on 2026-12-11.
- Verification: three contract test files, 186 tests, all pass.

## [Unreleased] - 2026-12-11 (lot fit and two entry rules together, full EA)

`InpFitLotToApprovedRisk`, `InpCandleThreeBarOnly` and `InpBreakerFirstRetestOnly` all off (`full0-*14`) against
all on (`full1-*14`). Full EA, 14 symbols, `Model=1`, $10,000, one run per arm.

| window | off: trades / net / PF / DD | on: trades / net / PF / DD |
|---|---|---|
| 07.06-08.03 | 1444 / -939 / 0.71 / 10.1% | 1758 / -431 / 0.88 / 6.9% |
| 08.03-08.31 | 1495 / -685 / 0.81 / 10.1% | 1587 / +140 / 1.04 / 6.1% |

Both off arms tripped the basket equity stop (07-28, 08-28); neither on arm did. Over the days both arms were
trading: July -939 -> -481 (PF 0.71 -> 0.85), August -685 -> +187 (PF 0.81 -> 1.05); symbols better / worse 8/6
and 9/5.

**Not shown to be profitable.** July still loses, and August without its five best trades is -325. Forex loses in all
four runs (matching days: -652 -> -560 and -407 -> -387); synthetics go -287 -> +79 and -279 -> +574. The three
switches were not separated here, so no single one is credited. Defaults unchanged.

## [Unreleased] - 2026-12-10 (restart recovery of risk reservations restored)

Commit `2b43165` had removed `CEAOrchestrator::RestoreAsyncRiskReservations()` and the startup check that called it
in both EAs, so reservations for journaled, unresolved orders were not rebuilt after a restart.

- Both restored. After journal replay, each unresolved intent gets its shared risk reservation back. **Behaviour
  change:** if the replay is incomplete or a record is invalid, `OnInit` now returns `INIT_FAILED` and the EA does
  not start. The Strategy Tester is unaffected (it neither writes nor replays the journal).
- Three stale tests updated (heartbeat counters, two checkpoint tests that read a removed file).
- Verification: three contract test files, 185 tests, all pass. Scratch copy of both EAs: 0 errors, 0 warnings
  (ONNX resource stubbed). The local account journal held 20 requests, all resolved, on 2026-12-10. Not exercised
  by an actual restart with an unresolved order.

## [Unreleased] - 2026-12-10 (lot fit at send, off by default)

The final send check refuses an order whose stop risk exceeds the percent approved at sizing. In four earlier
Full EA runs it refused 1,077 strategy orders this way. In one run (d1-sep, 151 refusals) the excess was at most
0.58% of the approved figure, 142 of them under 0.1%: drift between sizing and sending, not a larger trade.

- `InpFitLotToApprovedRisk` (default **false**): when the measured risk is over the approval, send one volume
  step less. The final check then runs on that volume against the same approved percent, so nothing above the
  approval is sent. An order already at the broker minimum lot is still refused. Logged as `[EXECUTION-LOT-FIT]`.
- Applies to strategy entries sent through `CTradeExecutor` only; grid, scalp and spike sends are unchanged.
- Offline check on those four runs' journals: one step would cover 1,007 of the 1,077; the other 70 were at the
  minimum lot.
- Verification so far: a scratch copy compiled with 0 errors and 0 warnings (ONNX resource stubbed). Three contract
  test files: 185 tests, 7 problems, the same 7 as the last commit (all 185 pass since the entry above).

Full EA, default 6 symbols, `Model=1`, $10,000 (`fit0-*` off, `fit1-*` on). `fit0-sep` reproduces the earlier
`d1-sep` result, so the switch does not change default behaviour.

| window | off: trades / net / PF / DD | on: trades / net / PF / DD | refused off -> on | lots reduced |
|---|---|---|---|---|
| 09.07-09.21 | 683 / +787 / 1.39 / 3.8% | 691 / +875 / 1.50 / 3.5% | 151 -> 4 | 104 |
| 07.06-08.03 | 1083 / -873 / 0.71 / 10.1% | 1594 / -314 / 0.92 / 8.7% | 202 -> 23 | 211 |

The July totals are **not comparable**: with the setting off the basket equity stop tripped on 07-25 and nothing
opened afterwards. Entries before 07-25 only: off 1071 trades / -858 / 0.71, on 1065 / -415 / 0.85. So the setting
did not add trades; it filled them at once at one step less. Both arms still lose in July. One run per arm.

Noted, unchanged: the basket equity stop (`InpBasketEquityStopDrawdownPct = 10`) releases only on a new equity
high, so with nothing open it stays on until the EA restarts. Runs it cut short: `fit0-jul`, `lc2-jun`,
`long-jun` and `long-nov` (Mean Reversion), `nov02-nov16` (Support/Resistance), and the `r0`/`r1-jul` arms above.

## [Unreleased] - 2026-12-10 (revised entry rules, all off by default)

Reading the strategy code against the per-strategy trade logs (base-jun, oct05-oct19, nov02-nov16) turned up the
following. Each fix has its own input, **off by default**, so old and new can be compared with one build.

| input | what the old code did | evidence in the old logs |
|---|---|---|
| `InpOrbFirstBreakOnly` | Opening Range Breakout signalled again on every later bar still outside the range | entries within 4 bars of a prior one: -708; first entries: +41 |
| `InpTurtleOneShotSweep` | Turtle Soup's 4-bar lookback re-signalled one sweep, even after price closed back through the level | follow-on entries -253 |
| `InpSrWithTrendOncePerBar` | S/R had no per-bar limit (747 same-bar re-entries); bounces ignored the EMA trend; the EMA score point was granted whichever way the trend ran | bounce trades lost in all three windows (-993 total) |
| `InpBreakerFirstRetestOnly` | Breaker Block re-traded the same zone | follow-on entries -343; first entries +65 |
| `InpLiqSweepInsideOpen` | A bar that opened beyond a level and closed back across it counted as a sweep | not separable in the logs |
| `InpCompressionRevised` | Squeeze bar count carried over after a release with no breakout; a momentum-only strategy was regime-gated as a fade (zeroed in trends) | 95 trades, PF 0.48 in base-jun |
| `InpCandleThreeBarOnly` | (design choice, not a bug) | stars and soldiers/crows +1,016; one and two bar patterns -703 |

The EMA score point in `SRTradingStrategies.mqh` is not changed: it only inflates bounce confidence, and the new
rule filters direction before that confidence is used. Built with 0 errors / 0 warnings.

First comparison, 2026.07.06-08.03, 14 symbols, each strategy alone, Model=1, $10,000, runs `r0-jul` (old) and
`r1-jul` (new). This window was not used to derive the rules.

| strategy | old: trades / net / PF | new: trades / net / PF | symbols better / worse |
|---|---|---|---|
| Candlestick | 1368 / -316 / 0.92 | 720 / +1863 / 1.69 | 11 / 3 |
| Breaker Block | 971 / -964 / 0.66 | 979 / -571 / 0.84 | 11 / 3 |
| Range Compression | 102 / +66 / 1.14 | 96 / +100 / 1.23 | 6 / 3 |
| Support/Resistance | 1673 / -229 / 0.95 | 1653 / -191 / 0.97 | 7 / 7 |
| Liquidity Sweep | 1107 / -665 / 0.84 | 1002 / -674 / 0.84 | 6 / 8 |
| Turtle Soup | 1678 / -882 / 0.81 | 1458 / -947 / 0.81 | 5 / 9 |
| Opening Range Breakout | 854 / -205 / 0.95 | 197 / -298 / 0.84 | 5 / 9 |

Some July runs hit the 10% basket equity stop and opened nothing afterwards: old Breaker Block (from 07-27),
both Liquidity Sweep arms (07-24/25) and both Turtle Soup arms (08-01). Over the days both arms were trading:
Breaker Block -964 -> -451, Liquidity Sweep -539 -> -674, Turtle Soup -858 -> -947.

Second window, 2026.08.03-08.31, same settings (`r0-aug`, `r1-aug`); no run hit the halt.

| strategy | old: trades / net / PF | new: trades / net / PF | symbols better / worse |
|---|---|---|---|
| Candlestick | 1277 / +309 / 1.08 | 730 / +863 / 1.30 | 7 / 7 |
| Breaker Block | 1194 / -448 / 0.86 | 897 / +123 / 1.04 | 8 / 6 |
| Range Compression | 99 / +347 / 1.74 | 98 / +332 / 1.71 | 0 / 4 |

Candlestick and Breaker Block improved on both windows; Range Compression shows no real difference. The Candlestick
gain is concentrated: its five best trades are 618 of the 863. These are single-strategy runs, so the effect inside
the full EA was not measured by these runs (see the 2026-12-11 entry). Defaults unchanged.

## [Unreleased] - 2026-12-10 (baseline matrix, exit-setting runs, forex allowlist switch)

**Per-strategy baseline** `base-jun` (each strategy alone, 14 symbols, 2026-06-01..06-29, `Model=1`, cold, floor
0.50). One window; Breaker Block's run was flagged invalid (0.67% missing minutes) so its row is indicative only.
Net by strategy: Daily Level Breakout +1,292, Momentum +1,352, Donchian +1,208, FVG Scalper +396, ICT Structure
Shift +328, Asian Range Break +303, Trend +78, Volatility Breakout +55; losing: Volatility Trend Pullback -812,
Liquidity Sweep -467, Opening Range Breakout -372, Range Compression -357, Support/Resistance -263, Candlestick
-239, Breaker Block -215, Turtle Soup -209.

**What the trade logs say (3 windows: base-jun plus oct05-oct19 and nov02-nov16, all strategies pooled):**
- The result is decided by symbol class, not strategy. Boom/Crash are positive in all three windows; the two Step
  Index symbols lost in every strategy in the only window that included them (-3,058); forex lost in jun and oct.
- Counter-drift entries (Boom buy, Crash sell) sum -3,606 across the three windows versus +21,800 for with-drift
  entries, and are negative in about 12 of 18 strategies. The Full EA test of `InpSyntheticDriftOnly` (above) was
  mixed (3 of 4 windows positive, net about +0.3k), so the switch stays off pending the arms below.
- Forex: over EURUSD/GBPUSD/USDJPY, Asian Range Break is positive in all three windows (+273/+152/+272); the other
  20 strategies sum negative there (e.g. Turtle Soup -648, Volatility Breakout -471, Support/Resistance -444).
- Most strategies have a 55-74% win rate but average winner well below average loser (Volatility Trend Pullback
  4.49 vs -12.98; only 66 of 1,089 trades reached the 2R target while 649 were closed by breakeven/trail).

**Exit-setting runs, Full EA, 6 symbols** (`InpLifecycleAtr*Mult` 0 / 1.0,2.0,1.0 / 1.5,3.0,1.5):

| window | points (default) | ATR 1.0/2.0/1.0 | ATR 1.5/3.0/1.5 |
|---|---|---|---|
| 2026-06-01..06-29 | -271 | -448 | -550 |
| 2026-11-16..12-07 | -702 | -53 | not run |

Mixed: ATR exits are worse in June and better in November, so no default changes. The 1.5/3.0/1.5 November run
was stopped to free the machine. This is one window each and the strategy mix is not separable.

**Tested and rejected offline:** pausing a strategy on a symbol after a losing run (rolling window of 10-20
trades, pause 48-120 h), replayed on the stored per-strategy trades. It cut profit in base-jun (1,991 to 950-1,750)
and oct05-oct19 (7,106 to 2,500-5,400) and only helped in nov02-nov16 (836 to 2,100-3,200). Not implemented. The
replay ignores position overlap and sizing, so it is a screen, not a backtest.

**Fresh-window arms, Full EA, 6 symbols** (`b0` = defaults at the time, `fx1` = forex allowlist `14`, `fxdr` = `fx1`
plus `InpSyntheticDriftOnly=true`; jun and nov were also used to find the pattern, so they are in-sample):

| window | b0 | fx1 | fxdr |
|---|---|---|---|
| 7-21 Sep | +623 | +404 | +612 |
| 3-17 Aug | +87 | +12 | +778 |
| 13 Jul-3 Aug | -473 | +51 | +112 |
| 1-29 Jun (in-sample) | -271 | +1,113 | +1,716 |
| 16 Nov-7 Dec (in-sample) | -702 | -359 | +16 |

Drift on top of `fx1` is better in 5 of 5 windows (+208, +766, +61, +603, +375). The forex allowlist alone is
better in 3 of 5 and worse on both fresh two-week windows, and most of its gain comes from non-forex symbols
(forex trades fall from hundreds to under 40), so it is not causally attributable. **Allowlist stays off.**

**Default changed: `InpSyntheticDriftOnly` is now `true`** (consensus entries on Boom/Crash must go with the drift:
sell Boom, buy Crash; Spike Hunter unaffected). Evidence: the five `fx1` vs `fxdr` comparisons above, the earlier
Full EA drift test (3 of 4 windows positive), and the per-strategy logs (counter-drift -3,606 vs with-drift +21,800).
Set it to `false` to restore counter-drift entries. Verified after recompiling (0 errors / 0 warnings): a default
Full EA run on 7-21 Sep gave +787 (same as the earlier drift arm) with 0 Boom buys and 0 Crash sells.
Caveat: all windows are 2-4 weeks on 6 symbols; a regime where counter-drift spikes pay would not show here.

**New input, default off:** `InpForexStrategyAllowlist` (comma list of `ENUM_STRATEGY_INDEX` values, e.g. `14` for
Asian Range Break). When set, only those strategies are enabled on forex pairs (synthetics untouched; an
unparseable list is ignored and printed as `[FOREX-ALLOWLIST]`). Built with 0 errors / 0 warnings. Full EA arms on
the jun and nov windows are queued; no default changes without a result on both.

## [Unreleased] - 2026-12-08 (strategy reliability pass)

`sync_and_compile.ps1 -All`: 0 errors / 0 warnings, eight programs. One diagnostic week was backtested
(2026.10.13-10.20, `Model=1`, 6 symbols, cold state). **It is signal-flow evidence, not a performance result**:
`run_window.ps1` rejected every run for 10,077 of 10,080 heartbeat samples. The batch 300i figures below do not
describe this tree.

- Fixed the microstructure feed discarding every tick (`tick.time_msc > 999`, introduced in `e2e57e6`). OFI/VPIN
  never warmed up, so every non-synthetic trade was vetoed. After the fix the three FX pairs filled 86 times;
  before it, none. VPIN warm-up still delayed the first FX fill by 1-3 simulated days. **Batch 300f measured the
  FX book as losing, and the default `InpSymbolsToTrade` still lists five FX pairs.**

- Roster cap raised 25 -> 36: 23 indicator rows plus 5 AI rows did not fit under the old cap.
- Added and wired `Volatility Trend Pullback` (`InpEnableVolatilityTrendPullback`, `InpWeightVolatilityTrendPullback`).
- Loosened entry gates and softened base confidence multipliers across ICT/SMC, session, trend, breakout and
  reversion rows. Mean Reversion now allows trading while the Hurst engine is unwired or warming up (the ADX
  lockout still fails closed). A CHoCH now flips structure polarity immediately.
- `CSignalGuards::IsSignalTradable` now rejects a missing entry/stop/target and a stop and target on the same
  side of the entry.
- A missing live quote rejects the setup instead of substituting a bar price; Momentum no longer invents a 1%
  stop without ATR. Liquidity Sweep, Range Compression and Volatility Breakout measure stops from the live quote.
- ICT Structure Shift displacement must point in the trade direction.
- `TEST_PROFILE_ICT_SMC_SUITE` enables the ICT/SMC rows, not only Candlestick.

### Per-strategy sweep tooling and execution fixes (later the same day)

- New `Tools/run_strategy_sweep.ps1` + `Tools/analyze_strategy_sweep.py`: each strategy runs alone through the
  tester (`InpSingleStrategy`, cold state, charts and `.set` backed up and restored) and writes its own journal,
  trades, summary and verdict under `Tools/artifacts/sweeps/<name>/<strategy>/` (git-ignored), plus a
  `SCOREBOARD.md`. It refuses to start if port 3000 is taken (the tester's local agent needs it) and treats a
  run that did not finish as invalid, never as a result. See `Tools/README.md`.
- `CalculateStopLoss` rounds the stop toward the entry. Rounding to the nearest price step could widen the stop
  past the sized distance, and the final risk check then blocked 37-45% of orders. Blocks fell 315 -> 175 and
  243 -> 194 on two windows; a residual ~1e-5 percentage-point excess still blocks some orders (cause not yet
  found, likely a sizing/execution mismatch; the check stays fail-closed).
- `CTradeManager::IsCloseDeferred`: after a `TRADE_RETCODE_MARKET_CLOSED` close failure the position is not
  re-closed until a new tick arrives, so the max-hold exit no longer spams the weekend market.
- New input `InpSyntheticDriftOnly` (default **false**): rejects Boom BUY and Crash SELL (`synthetic_counter_drift`).
- Fixed the `[VALIDATOR-CONFIG]` log line printing its arguments in the wrong order.

### Measured results (Model=1, M15, deposit 10000, cold; two weeks each; Crash/Boom 1000, V75, EURUSD, GBPUSD, USDJP)

Single strategy, shipped gates, then with the quality floors relaxed in the tester only:

| Strategy | 5-19 Oct before -> relaxed | 2-16 Nov before -> relaxed |
|---|---|---|
| Mean Reversion | -96 (11 trades) -> +117 (418) | +121 (8) -> +1,288 (359) |
| RSI2 Pullback | +80 (6) -> +53 (55) | -45 (11) -> +197 (55) |
| Daily Level Fade | -21 (5) -> +47 (10) | no trades -> +29 (3) |
| NY Open Gap | +28, unchanged | -140, unchanged |

Mean Reversion, RSI2 and Daily Level Fade are silenced by the post-consensus quality floor (a 0.65 strategy
scores ~0.589 against a 0.612 floor). ICT Session Gap and Gap Continuation produced no signals in these windows.
**Superseded by the long-window check below: the two-week gains were not repeatable, so the floor stays.**

### Long-window check of the two relaxed-floor leads (14 symbols, `Model=1`, floors 0.55, each strategy alone)

| Window | Mean Reversion | RSI2 Pullback |
|---|---|---|
| 1 Jun - 13 Jul (6 weeks) | -1,012 (PF 0.73, 904 deals, DD 10.1%) | +93 (PF 1.03, 541 deals) |
| 16 Nov - 7 Dec (3 weeks) | -679 (PF 0.77, 647 deals, DD 10.0%) | -355 (PF 0.79, 254 deals) |

Mean Reversion loses on both fresh windows and its worst symbol is Crash 1000 (-471, -215). RSI2 is break-even to
losing; its few positive symbols (Step Index 200, Volatility 10 (1s), Jump 25) flip sign between windows. The
earlier +1,288 (2-16 Nov) was a favourable two-week sample. **Do not lower the quality floors for either
strategy.** The full EA already enables both with the shipped floors, where they rarely trade.

Full EA, net P&L (profit factor), same build except the named switch:

| Window | before fixes | fixes only | + `InpSyntheticDriftOnly` | + lower gates | + Momentum |
|---|---|---|---|---|---|
| 7-21 Sep | +556 (1.30) | +623 (1.35) | +787 (1.39) | -79 (0.96) | +423 (1.20) |
| 3-17 Aug | +248 (1.13) | +87 (1.05) | +714 (1.40) | +122 (1.06) | +271 (1.13) |
| 5-19 Oct | n/a | +917 (1.50) | +929 (1.53) | n/a | n/a |
| 2-16 Nov | n/a | -22 (0.99) | -365 (0.82) | n/a | n/a |

Reading: the drift switch is positive in two windows and negative in November; almost all of its gain is one
Boom week (Aug, +474). Lower gates lose on Sep and Momentum doubles drawdown (7.3% vs 3.5%). **None is
justified as a default; all stay off.** Fixes-only vs before is mixed (+67 / -161) and path-dependent, so no
performance claim is made for the fixes; they are correctness fixes. Each window is one 14-day sample.

## [Unreleased] - 2026-11-28 (batch 300i - cold re-baseline on the edited working tree)

The tree measured here is the uncommitted working copy on top of `2324319` (143 files, +12,611/-17,676):
the async execution-ownership work, dashboard auth, native70 exporter, optional-AI hardening, and the
expanded 13-symbol default universe. `sync_files.ps1` ran first, then `sync_and_compile.ps1 -All` reported
0 errors / 0 warnings for all eight programs. Six cold windows were then executed: every run started with all
four tester state files deleted, `Model=1`, deposit 10,000, quorum profile 1, risk 1.0/6.0/18.0, lot floor 3.0,
no lot-to-symbol-budget scaling, and every input that varies - including the eight stop-geometry switches at 0 -
written explicitly into the `.ini`.

### Reference book (Crash 1000 + Boom 1000), the four factory windows

| window | new tree | balance | fills | pre-edit build | delta |
|---|---|---|---|---|---|
| 2026.08.01 -> 08.07 | **+22.999%** | 12,299.89 | 238 | +21.100% / 193 fills | +1.90 pp |
| 2026.09.01 -> 09.07 | **+22.109%** | 12,210.87 | 218 | +9.770% / 194 fills | +12.34 pp |
| 2026.09.22 -> 09.28 | **+25.303%** | 12,530.28 | 234 | +39.266% / 194 fills | -13.96 pp |
| 2026.10.13 -> 10.19 | **+14.650%** | 11,464.99 | 216 | +20.793% / 201 fills | -6.14 pp |
| mean (4 windows) | **+21.265%** | - | 226.5 | +22.732% | -1.47 pp |

- Mean is 1.47 pp lower but the dispersion collapsed: stdev 4.61 pp across these four windows versus
  12.22 pp on the pre-edit build. The +39.266% outlier is now +25.303%, and the +9.770% window is now +22.109%.
- Fills rose about 20% (193-201 -> 216-238 per window). Boom is now a co-payer in all four windows
  (+1,282.74 / +1,131.37 / +923.51 / +1,122.89) instead of a rounding item; Crash carried
  +1,017.15 / +1,398.91 / +1,287.36 / +342.10.
- No window lost money, no run dipped below a 0.5 pp equity drawdown from the 10,000 start
  (lowest sampled balance 9,949.16), and every run's terminal log ends with
  `last test passed with result "successfully finished"`.

### The new 13-symbol default, two windows

| window | result | balance | fills |
|---|---|---|---|
| 2026.08.01 -> 08.07 | **+1.008%** | 10,100.79 | 294 |
| 2026.09.22 -> 09.28 | **-3.557%** | 9,644.34 | 292 |

Per symbol (net USD / closes), in the order the runs reported them:

| symbol | 08.01 window | 09.22 window |
|---|---|---|
| Crash 1000 Index | +563.00 / 60 | -54.72 / 67 |
| Boom 1000 Index | +37.06 / 16 | +303.99 / 8 |
| Jump 25 Index | +40.23 / 20 | +36.92 / 21 |
| Step Index | +22.56 / 15 | +63.78 / 25 |
| Jump 10 Index | -189.61 / 89 | -18.83 / 70 |
| Step Index 200 | -155.12 / 13 | -164.94 / 17 |
| Volatility 10 (1s) Index | -125.71 / 29 | -120.76 / 20 |
| Volatility 75 Index | -91.62 / 52 | -401.10 / 64 |
| EURUSD / AUDUSD / GBPUSD / USDJPY / GBPJPY | 0 fills | 0 fills |

The two symbols that pay are the two that paid before. The six new synthetic rows added 183 and 171 fills
and a net -562.06 and -705.63 USD. Against the reference book on the same two windows (+22.999% and +25.303%)
the expanded default is **-22.0 pp and -28.9 pp** - a mean of 25.5 pp lost per window.

`[RISK-LOT-FLOOR]` fired 1,057 times in the 08.01 window and 1,134 times in the 09.22 window, of which
Jump 10 Index alone accounts for 834 and 853 - that symbol's risk-derived size is under the 3.0 floor almost
every entry, so its P&L is floor-sized rather than risk-sized.

### Why the five FX legs never trade

In both expanded-universe windows the FX pairs produced **zero fills**, and every FX intent died at the
same filter:

`[POST-CONSENSUS-FILTER] <symbol> | filter=ofi_readiness | VETO | enabled OFI engine is not warmed up`

- 3,547 vetoes in 08.01 -> 08.07 (GBPJPY 854, USDJPY 831, GBPUSD 727, EURUSD 696, AUDUSD 438)
- 3,995 vetoes in 09.22 -> 09.28

The gate is `Core/Management/PostConsensusValidator.mqh:352`, which returns `ofi_not_ready` while
`COrderFlowImbalanceEngine::IsWarmedUp()` (true only when `m_tickCount >= m_slowWindow`) is false. The feed
that increments the counter is the polled microstructure loop at
`Core/Orchestration/OrchestratorMathEngineHub.mqh:334-368`, which skips any symbol whose `SymbolInfoTick`
is stale beyond `maxTickAgeSeconds`, invalid, or unchanged since the previous poll. FX symbols never clear
that gate in the tester, so no FX intent survives consensus and the pairs are dead weight in the default
universe until the feed warms. This is a correctness finding, not a tuning finding.

### Harness corrections found this batch

1. The tester agent log is **no longer truncated at the start of each run** on this build: run 2's journal
   began with run 1's full segment (0.56 GB), run 3 with runs 1-2 (0.86 GB), run 4 with all three (1.12 GB).
   Parse the last run only (`seg2.py` does); the old `segment-by-offset` driver logic raises on this build.
2. Wall clock per 7-day window is now 32.7-48.1 min (mean 40.7) versus 19-36 min pre-edit, with journals of
   0.29-1.12 GB. `InpLogVerbosity=3` on this build emits far more lines (a 13-symbol window is ~10 GB of log
   over six runs).
3. The terminal profile still has the EA attached to a GBPJPY,H1 chart, so the live demo instance trades
   inside the same terminal while the tester runs; the `Trades` lines in the terminal log during a run are
   demo fills, not backtest fills. Wall clock includes that contention, so window timings are not comparable
   across sessions.
4. The previously documented rules still hold: write every varying input explicitly into the `.ini`
   (omitted keys inherit the last run's value), `.set` string inputs must be plain values, and swap `ToDate`
   before `FromDate`.

## [Unreleased] - 2026-11-27 (broker-native mixed default universe)

- The main EA now defaults to Crash 1000, Boom 1000, two volatility, two jump, two step, and five requested FX symbols. Manual instrument discovery uses suffix-free broker-native names; legacy `.0` user inputs still normalize for compatibility.
- Native70 export now resumes valid legacy v3 metadata without weakening exact v4 schedule checks, keeps closed bars in the open-ended current chunk, excludes the forming bar, and caps current-day tick synchronization at available time instead of waiting for future ticks.
- The exporter opens temporary per-symbol H1 charts to synchronize broker history and processes newest chunks round-robin across all 13 configured symbols. This avoids delaying FX coverage behind slow older synthetic tick history while preserving resume signatures and the hard byte cap.
- Canonical Colab/Kaggle notebooks and deployment handoffs now use the escaped terminal-local MQL5 resource form `Resources\\model.onnx`; every fallback preflight accepts the exact zero-padded `feature_00..feature_69` native schema. Both EA entry points compile with 0 errors and 0 warnings, and all 356 Python regressions pass.
- Native ONNX validation now requires the exact batch dimensions `[1,60,70]` and `[1,3]`, not merely matching suffixes.
- Legacy neural online training, pseudo-labeling, and weight mutation default off. The registry no longer forces learning on, and the weight-mutation gate now covers every currently audited inference-affecting mutation path, including the private training-buffer insertion helper.
- Interrupted native exports can be finalized into a conservative verified partial manifest. Finalization requires an explicit end date matching the exporter's stable chunk schedule, rejects active temporary writes, publishes atomically on the same volume, verifies every chunk, and restores the prior manifest on failure.
- The verified broker snapshot contains 139 chunks, 272,871 rows, and 280,898,634 bytes across all 13 configured symbols. It is partial for every symbol; the five FX symbols currently have one 55-row chunk each. No model was trained or deployed.
- Export completion metadata is staged before CSV publication, incomplete broker history is reported truthfully, and the aggregate CSV/metadata/temporary-file budget remains capped at exactly 40,000,000,000 bytes. Full-universe broker coverage remains partial where history or native tick features are unavailable.
- Historical cold-window results measured narrower synthetic universes and do not establish performance for the expanded default. Existing attached EA instances may retain previously saved input values until reset or edited.

## [Unreleased] - 2026-11-26 (execution ownership and optional-AI hardening)

- Synchronous market sends now require a durable PREPARED intent before `OrderSend`; uncertain outcomes retain reservation ownership until exact broker reconciliation. Definite failures are tombstoned durably before release.
- Async replay accepts only supported journal schemas, enforces immutable identity and legal lifecycle transitions, rejects inconsistent terminal evidence, and restores reservations without expiry. Aggregate fill volume/value comes from broker entry deals, not `MqlTradeResult`.
- New async orders carry a deterministic broker comment (`AT:` plus two 32-bit hashes) derived from the stable idempotency key. It fits the broker's 31-character limit and supports unique anonymous-order recovery; legacy `AsyncTrade` comments retain conservative matching.
- Synchronous comments are normalized to 31 characters before durable preparation and send. Both EA entry points now forward deal additions to scalp reconciliation.
- Python Bridge recovery no longer waits for dashboard readiness. ONNX health requires both a loaded model and a usable feature pipeline; AI-only startup requires a healthy enabled live voter. Missing raw history or indicator buffers causes abstention instead of synthetic neutral inputs.
- AI adapters are opt-in, active-only, and dynamically health-gated. Traditional strategies remain independent of Python, ONNX, and external AI. AI-only startup fails closed when no healthy enabled live voter exists.
- Python Bridge and local MT5 ONNX now have separate deployment contracts: 60 x 57 projected bridge features versus 60 x 70 native ONNX features. Exported feature columns must be contiguous and match the explicit target; raw OHLCV cannot substitute for native tick-derived training inputs.
- Python feature parity repairs cover historical ATR normalization, lagged MACD, SMA50 feature 48, real-OHLC ATR normalization, non-circular lags, warm-up ATR backfill, and conservative stop-first triple-barrier ties. Final and CPCV fold scalers now fit the feature axis rather than timestep-feature columns.
- Removed five proven-dead Python modules after repository-wide consumer checks: `sync_mql5_v2.py`, `training_core.py`, `derpp_buffer.py`, `regime_detector.py`, and `turbulence.py`. The self-contained `mql5_v2.py` retains its own tested regime/turbulence implementation and was not replaced by those modules.
- Added a regression proving synchronous retries receive fresh request/idempotency identities while duplicate suppression remains active for the same submission.
- Dashboard access now supports a configured HTTP token and browser-compatible WebSocket subprotocol authentication, validates Host/Origin, bounds request bodies and sends, rejects malformed consensus data, and survives log replacement, truncation, same-size rewrites, and split UTF-16 reads. The launcher forwards the dashboard token to Vite; the EA now forwards `InpDashboardApiKey` without logging payload previews.
- Active neural checkpoint loading is transactional: parse into an isolated instance, reject invalid sample counts and inexact footer lengths, verify checksum and weights, then install state. Cold start resets model state before saving; the isolated loader's terminal stack/memory behavior remains unmeasured.
- Python Bridge HTTP requests now forward `InpPythonBridgeAuthToken` as a Bearer token matching server `ZMQ_AUTH_TOKEN`, reject header-injection characters, and keep the token out of logs. Blank-token local compatibility remains explicit.
- Generated Colab family and universal stacker cells are syntax-valid and use the exact-allowlist safe pickle loader. Protocol-4 non-contiguous NumPy arrays round-trip through the supported reconstruction globals; every generated pure-Python notebook cell is now compile-checked.
- Verification: 231 Python tests pass with one existing skip. The standalone notebook smoke reports 56/56 checks passed and ONNX/PyTorch numerical parity within tolerance. Both EA entry points compile with 0 errors and 0 warnings, the 315-header all-in-one sweep reports 0 errors and 0 warnings, and the dashboard production build succeeds. Full frontend lint still reports pre-existing React-hook and regex-escape findings outside the WebSocket change; that hook is lint-clean. The synthetic CPCV deployment gate still fails and is not trading-performance evidence.
- No live-broker crash/restart reconciliation or new profitability backtest was performed in this remediation.

## [Unreleased] - 2026-11-25 (batch 300g - three stop-geometry arms measured: all three rejected, two were inert)

### The three switches, all default-off
A reader of the repo argued that fixed stops are wrong (2xATR stop, 4xATR target, snap to the last H1 swing
when it is tighter but still 1.5-3 ATR away, min RR 2.0, lot size following the stop) and that our stops/trailing
are too tight for a real account. Instead of rewriting the resolver, the three claims became three arms with
explicit switches, shipped at 0:

| switch | effect when > 0 |
|---|---|
| `InpStopAtrTimeframe` | 1 reads **H1 ATR(14)** for the stop resolver instead of the chart timeframe |
| `InpSwingSnapAtrMin` / `Max` / `BufferPips` / `LookbackBars` | snap the stop just past the last H1 swing when that stop is tighter than the designed one and still 1.5-3 ATR away |
| `InpLifecycleAtrBreakevenMult` / `TrailingMult` / `ActivationMult` | breakeven buffer, trailing distance and trailing activation scale with ATR instead of fixed points (activation replaces the `min(distance,100)` cap) |

### Window and arm results (cold, `Model=1`, 6/18 shipped defaults, `Crash+Boom`)
Window `2026.08.01`->`08.04` (3 simulated days, 4,320 one-minute samples), every switch written explicitly in
every `.ini`:

| arm | balance | delta | fills | closes |
|---|---|---|---|---|
| witness, all eight switches at 0 | 10,351.85 | **+3.519%** | 82 | 82 |
| `InpStopAtrTimeframe=1` (H1 ATR) | 10,351.85 | +3.519% | 82 | 82 |
| swing snap 1.5-3.0 ATR, 5 pips, 15 H1 bars | 10,351.85 | +3.519% | 82 | 82 |
| ATR exits, breakeven 1.0 / trailing 2.0 / activation 1.0 ATR | 9,515.69 | **-4.843%** | 107 | 107 |

**None of the three ships.** Two arms are identical to the witness to the cent, the third is -8.36 pp.

### Why the H1 ATR arm is inert
With `InpUseStrategyStops=true`, every candidate arrives carrying a stop the contributing strategy already
proposed, so `CalculateStops` never enters its own ATR branch - swapping the ATR timeframe there changes
nothing that reaches an order. The "ATR-based stop" the reader described is not our SL logic: the fixed
constants live in the strategy layer (candlestick 2xATR / swing +/-10 points capped at 3xATR, support-resistance
1.0xATR stop with 2.0xATR target, momentum 2xATR with a 1% fallback), and the resolver only clamps them
(`minSlPips = max(brokerMin, STOPS_LEVEL)*1.5, max(spread*3, 8)`, ceiling `3xATR` or %-of-price) and lifts the
target to `SL*minRR`. If fixed stops are the complaint, the change has to happen where the constants are - not
in the resolver.

### Why the swing-snap arm is inert
**0** `[STOP-SWING-SNAP]` events in 82 trades. The designed stop is already at or above the spread floor on this
book (176 `stop pinned to floor` lines in the same run), so the band where a swing stop is *tighter than the
designed stop* and still >= 1.5 ATR is nearly empty. It also produced 0 events when the same switch ran with the
H1 ATR band, so the ATR source is not the only reason. This arm cannot be judged without a probe line that
reports the swing distance and band it rejected; that is open work, not a result.

### Why the looser exits lose
Widening breakeven/trailing to 1.0/2.0/1.0 ATR did not let trades breathe into profit: it produced **25 more
fills** and a net of **-484.31** (Crash -329.46 over 82 closes, Boom -154.85 over 25). Rerunning the combined
arm (H1 ATR + snap + ATR exits) reproduced -4.843% to the cent, so the number is stable, not noise. On this book
the tight trailing is not what costs money - the extra trades are. The reader's commission argument is still
untested: this tester models spread in 1-minute OHLC and has no commission field, which is why a wider-trailing
arm can only be judged on a real-commission account.

### Two harness lessons from this batch
- **MT5 reuses the previous run's input value for any key the `.ini` omits.** A `snap` arm silently inherited
  `InpStopAtrTimeframe=1` from the run before it. Every switch is now written explicitly in every arm file.
- **A `.set` string input must be stored as a plain value.** Writing
  `InpSymbolsToTrade=...||...||0||...||N` (the numeric metadata form) made the terminal parse it as four
  symbols, accept one, and report `Accepted: 1 | Rejected: 3`. The first witness run of this session was lost
  that way and rerun.
- The tester agent log is truncated at the start of each run, so a run's journal must be copied before the next
  run starts.

### Code
`Core/Config/SharedEAInputs.mqh` (8 inputs + mappings), `Core/Orchestration/OrchestratorConfig.mqh` (fields +
reset), `Core/Orchestration/CandidateBuilder.mqh` (`ConfigureStopGeometry`, `ApplySwingSnap`, ATR timeframe),
`Core/Trading/TradeManager.mqh` (ATR breakeven/trailing/activation, `activationPointsOverride`),
`Core/Management/PositionLifecycleManager.mqh` (`ConfigureAtrExits`, range-branch ATR buffer),
`Core/Orchestration/EAOrchestrator.mqh` (wiring + `[STOP-GEOMETRY]` line), `MultiStrategyAutonomousEA.mq5`
(duplicate mapping block). Eight-target compile: **0 errors, 0 warnings**.

## [Unreleased] - 2026-11-25 (batch 300f - currencies measured for the first time: rejected)

### Seven majors, cold, on the shipped 6/18 defaults
`InpSymbolsToTrade = "EURUSD,GBPUSD,USDJPY,USDCHF,AUDUSD,USDCAD,NZDUSD"`, tester chart `EURUSD M15`, `Model=1`,
nothing else changed. Universe gate passed cleanly: `[SYMBOL-VALIDATION] Accepted: 7 | Rejected: 0`, avg tick
volume 66,963-130,805 per row, so this is a strategy result, not a data result.

| window | currencies | synthetics (`Crash+Boom`, same defaults) | gap |
|---|---|---|---|
| 08.01 to 08.08 | **-4.632%** (9,536.78), 203 fills | +21.100% (12,110.05), 193 fills | -25.73 pp |
| 09.22 to 09.29 | **-5.615%** (9,438.49), 209 fills | +39.266% (13,926.57), 194 fills | -44.88 pp |

Six of seven rows negative in both windows (08.01: USDJPY -246.55, GBPUSD -144.46, EURUSD -43.19, USDCAD -41.85,
USDCHF -33.92, NZDUSD -0.66, AUDUSD +47.41).

### The loss is per trade, not per signal
Fill count is healthy (203 / 209 vs 193 / 194 on the synthetic book) and the spread gate is not the constraint.
Average net per close **-2.28 / -2.69** USD. The book trades at the lot floor throughout - 371 and 536
`[RISK-LOT-FLOOR]` lines - because a 1% risk ask at a 3x minimum-lot multiplier cannot be sized on 0.01 FX lots
with FX-sized stops on a 10k account. On Crash/Boom that floor is a feature (large point increments per minimum
lot); on majors it collects a couple of dollars per trade against a 1-minute-OHLC modelled spread.

### Shape caveat
FX heartbeats stop at Friday 20:54, so the slice is 7,179-7,182 samples versus 10,079 on synthetics. FX numbers
must be compared heartbeat-normalised, never as raw totals.

### FX sizing arms: per-trade risk 2% and floor off - both neutral-to-negative
| window | 1% shipped | 2% per trade | floor off (`InpMinLotRiskMultiplier=1.0`) |
|---|---|---|---|
| 08.01 to 08.08 | -4.632% (203 fills) | **-5.830%** (211) | **-4.632%** (203), identical to the cent |
| 09.22 to 09.29 | -5.615% (209 fills) | **-5.487%** (208) | **-5.615%** (209), identical to the cent |

The lot floor is inert on FX - it logged 371 / 522 `[RISK-LOT-FLOOR]` lines and disabling it changed nothing (same
fills, closes, net, balance). Doubling per-trade risk moves the two windows in opposite directions (-1.20 / +0.13 pp)
and both stay negative, because the 6/18 ceilings clamp concurrent size. Wall-clock oddity: the floor-off 09.22 arm
took 68 min / 464 MB journal versus 29 min on the baseline arm of the same window; cause not established, trades
identical. Conclusion: the FX loss is signal quality plus modelled 1-minute spread, not position size; currencies
stay out of the universe.

### Nothing shipped
Universe stays `Crash 1000 Index,Boom 1000 Index`. The remaining FX question is a different experiment: per-trade
risk above 1% or lot-floor disabled, run as its own universe. Not run here.

## [Unreleased] - 2026-11-25 (batch 300e - per-symbol override, risk ceiling on the two-row book, scalp verdict)

### The 25,000 loosening was replaced by a per-symbol override, and it reproduced the arm to the cent
New input `InpSymbolHardSpreadOverridesCsv = "Boom 1000 Index=25000"` (`Core\Config\SharedEAInputs.mqh`, right
after `InpSymbolsToTrade`); global `InpMaxEntrySpreadPoints` restored **25000 -> 15000**. Cold `08.01->08.08`,
nothing else changed: **+14.714%** (10,000 -> 11,471.44), 165 fills, Boom 31 closes +705.38, Crash 134 closes
+766.06, min 9,966.75 / max 11,485.28 — identical to the 300d 25,000 arm including all 268 `[RISK-LOT-FLOOR]` lines.

Two gates had to learn the override, and only one of them was obvious:
- `EAOrchestrator.mqh` (pre-consensus cutoff, `MathMax(hardSpreadCutoffPoints, symbolEntrySpreadLimit)`, CSV parsed
  case-insensitively with an invalid-entry fallback to the global value; `[VALIDATOR-CONFIG]` now prints
  `symbol_limit=`);
- `TradeMgrPreflight.mqh:127` (send-time). Opening only the first one still gave **0 Boom closes** — 202
  `[INTENT-STAGE] Boom ... outcome=REJECTED reason=Success` 17 ms after submit. The wrapper
  `TradeManager::ValidateExecutionPreflight` now passes `EffectiveEntrySpreadLimit(symbolName)` instead of
  `m_maxEntrySpreadPoints`; new members `m_symbolSpreadOverridesCsv` / `SetSymbolSpreadOverrides(csv)`, wired at
  `EAOrchestrator.mqh` next to `SetExecutionCostLimits`.
- Mapping: `MultiStrategyAutonomousEA.mq5` keeps its own duplicated input->config block (it does not call
  `PopulateSharedOrchestratorConfig`), so the new field had to be assigned there as well. This is audit item 35
  biting for real, a second time.

### `InpMaxDailyRisk` 4.0 -> 6.0, `InpMaxPortfolioRisk` 12.0 -> 18.0 (`MultiStrategyAutonomousEA.mq5`)
1% per trade unchanged, only the concurrency ceiling moved, four cold paired windows vs 4/12:
**+6.386 / +2.899 / +3.249 / +11.622 pp**, mean **+6.04 pp**, sd 4.04, **t 2.99**, **4/4**.
Mechanism from the journal: at 4% the engine refused entries with
`[RISK-DAILY-LIMIT] reason=daily_risk_would_exceed effective=3.97% + new=1.00% >= limit=4.00%`; at 6% the same
signals became Boom closes (31 -> 42, 42 -> 50, 28 -> 38). Batch 294 measured the same lever at 8/24 as **-5.26 pp**
on the eight-symbol book — the book changed, so the lever changed meaning.

### Boom outside the slice: +20.66 / +0.80 / -2.00 pp
`09.22->09.29`: `Crash+Boom` **+36.017%** (171 fills, Boom +1,407.71 / 42) vs fresh `Crash`-only control
**+15.353%** (165). `10.13->10.20`: **+9.171%** (169, Boom +178.87 / 28) vs **+8.368%** (175). July week stays
**-2.00 pp**. Out-of-slice mean +6.49 pp, sd 12.36, 2/3.

### Month-length window `07.01->08.01`: **+66.520%**, Boom +2,758.92 / 153 closes
834 fills, 99 min wall, min 9,986.33 / max 17,226.43. No 31-day `Crash`-only control exists, so this is not
attribution; it is evidence that the July week's loss does not compound, and Boom's own line is the largest
single-row contribution measured so far.

### Scalp engine: structurally dead on `Crash+Boom`, zero effect on P&L
`InpEnableScalpEngine=true`, cold `08.01->08.08`: **+14.714%**, 165 fills — identical to scalp-off to the cent.
0 `[SCALP-CLOSE]`, 19,897 `[SCALP-SIGNAL-REJECT]`, **all** `gate=spread_vs_atr` (Boom 10,008 / Crash 9,887). The
engine initialises and scans, and never produces a fillable signal, because synthetic quotes are far too wide
against ATR. No input changed; scalp needs a gate change or a non-synthetic universe, and `backtest_b290_scalp2.ini`
as written (`XAUUSD,Step Index`) is still unrun.

### Verified, built, and left parked clean
- Compile `OVERALL SUCCESS`, 0 errors / 0 warnings, eight programs (root EA 75,688 ms), after `sync_files.ps1` + `sync_and_compile.ps1 -All`.
- Defaults verified by omission (`b300e_final_w1.ini` carries only `InpQuorumProfile`, `InpMinLiveVoters`,
  `InpMaxRiskPerTrade`): cold `08.01->08.08` **+21.100%** (10,000 -> 12,110.05), 193 fills, Boom 42 closes
  +1,131.48, Crash 151 closes +978.57 — the 6/18 arm to the cent.
- Parked `.set` history cleared: every `MultiStrategyAutonomousEA.set.parked_*` (15 files, `b291` through `b300e`)
  removed; the Tester profile holds one `.set`.

### Harness note: a duplicate `.ini` key is a null arm, not a neutral one
MT5 takes the **first** occurrence of a duplicate key. The first `risk6_w1` ini carried `InpMaxDailyRisk=4.0`
followed by `=6.0`; the window returned +14.714%, exactly the 4% baseline, and the journal showed `limit=4.00%`.
Re-running after de-duplication gave +21.100%. All `Tools\b300e_*.ini` were then scanned key-by-key.

## [Unreleased] - 2026-11-24 (batch 300d - second-payer search: `Jump 75` rejected, `Boom 1000` shipped)
### The first answer was a gate, not a signal
Three cold `Crash + Boom 1000` windows reproduced the `Crash`-only arm **to the cent** (+10.837 / +2.614 / +4.075)
with zero Boom closes. The row was neither missing nor unscanned - `Boom 1000 Index` appears ~50,000 lines per
journal - it was vetoed on every candidate entry:
`[SIGNAL-REJECTED] Boom 1000 Index | reason=hard_spread_cutoff | spread_points=17185.0 > 15000.0` (1,077 vetoes per
window). Boom's quote is a constant ~17,185 points, so it can never pass a 15,000 send-time guard.

### The knob was `InpMaxEntrySpreadPoints`, not `InpSymbolMaxSpreadPoints`
`InpSymbolMaxSpreadPoints` (1500, `SharedEAInputs.mqh:120`) only feeds the universe builder (10x allowance for
synthetic indices). Raising it to 20,000 changed nothing - the log still printed `15000.0`. The gate is
`validatorHardSpreadCutoff = MathMax(m_config.hardSpreadCutoffPoints, m_config.maxEntrySpreadPoints)`
(`EAOrchestrator.mqh:1956`), i.e. `InpMaxEntrySpreadPoints` (default 15000, `SharedEAInputs.mqh:325`). Two
windows of that arm were discarded as invalid data.

### A wider gate had to be proved inert before it could explain anything
`Crash`-only with `InpMaxEntrySpreadPoints=25000`, cold, same windows: `08.01` **+10.837%** (168 fills, min 9,997.40 /
max 11,107.95) and `09.01` **+2.614%** (164 fills, min 9,755.57 / max 10,261.75) - the 15,000 numbers to the cent.
`Crash` never quotes near even 15,000, so the loosening has no effect on the payer and every delta below is Boom's.

### `Crash + Boom 1000` @25000 - five windows, all positive

| window | arm | Boom own net | `Crash` only | paired |
|---|---|---|---|---|
| 08.01 -> 08.08 | **+14.714%** (11,471.44 / 165 fills) | +705.38 / 31 closes | +10.837% | **+3.88 pp** |
| 08.08 -> 08.15 | **+20.169%** (12,016.89 / 170) | +376.54 / 34 | +15.786% | **+4.38 pp** |
| 09.01 -> 09.08 | **+6.871%** (10,687.08 / 167) | +623.66 / 44 | +2.614% | **+4.26 pp** |
| 09.15 -> 09.22 | **+19.809%** (11,980.91 / 162) | +764.13 / 39 | +17.682% | **+2.13 pp** |
| 10.06 -> 10.13 | **+16.135%** (11,613.45 / 175) | +909.36 / 38 | +5.134% | **+11.00 pp** |
| 07.01 -> 07.08 (out of slice) | +2.075% (10,207.47 / 181) | -104.62 / 35 | +4.075% | **-2.00 pp** |

Paired mean **+5.13 pp**, sd 3.41, **t 3.37**, **5 of 5** in slice; one out-of-slice window disagrees. Boom's mean
close is +22-24 USD, and it costs only 31-44 closes per window, so the payer's own throughput is unharmed (134-146
`Crash` closes against 157-186 alone).

### `Crash + Jump 75` was measured first and is dead
+4.553 / -1.559 / -0.805 % against `Crash`-only +10.837 / +2.614 / +4.075 % -> **-6.28 / -4.17 / -4.88 pp**. It is
throughput, not the row's own P&L: the payer's closes drop to 92/94/96 and `Crash` goes net-negative (-127.29, -91.86)
in two of the three windows. `Jump 75` stays out.

### Shipped (compile `OVERALL SUCCESS`, 0 errors / 0 warnings on all eight programs)
- `Core\Config\SharedEAInputs.mqh` -> `InpSymbolsToTrade = "Crash 1000 Index,Boom 1000 Index"`, with the five-window
  block and the rejected arm written above it.
- `Core\Config\SharedEAInputs.mqh` -> `InpMaxEntrySpreadPoints = 25000.0`, with the reason (Boom ~17,185 constant)
  and the inert-for-`Crash` control result written above it.
- Default proved by omission: `.set` parked as `.parked_b300d`, ini carrying neither input, cold `08.01->08.07` ->
  **+14.714%** (10,000 -> 11,471.44), 165 fills, Boom 31 closes +705.38, `Crash` 134 closes +766.06 - identical to
  the arm to the cent.

### Risk this ships with, stated plainly
The send-time disaster-quote backstop moves 15,000 -> 25,000 points (~+67%). Only two symbols are in the universe,
so Boom is the sole beneficiary, but that is an exposure argument, not a safety one. A per-symbol spread override
is strictly better and is not built - it is the first open item.

## [Unreleased] - 2026-11-23 (batch 300 - per-symbol attribution back, lot-floor uplift measured, uplift-off A/B)
### Attribution works on both builds (no code change)
- Full-file tag scan of the two `w1` journals: `[EXECUTION-RECEIPT]` and `Trade Closed ... Net Profit:` are
  present in both (472 / 472 merged, 404 / 403 pre-merge). The print sites are unconditional and async sending is
  off by default, so nothing needed restoring - the earlier claim was a tail-read error and is corrected in the
  Batch 299 entry above.
- Last-run close sums equal the heartbeat delta to the cent in both arms (+372.81 and +31.72), so this is
  reconciliation, not a lower bound.

### Why the August open moved 3.4 pp: Crash exposure, not the lot floor's size
`08.01 -> 08.08`, same window, same inputs, merged vs pre-merge:

| arm | fills | closes | close net | `Crash 1000` | `Jump 75` | `Jump 25` | `Step` | `Volatility 75` |
|---|---|---|---|---|---|---|---|---|
| pre-merge `09e18b0` | 256 | 256 | **+372.81** | **+489.07 / 106 closes** | -70.76 / 96 | -91.12 / 41 | -25.96 / 6 | **+72.77 / 3** |
| merged `f0c1bea` | 215 | 215 | **+31.72** | **+222.44 / 74 closes** | -88.26 / 89 | -62.19 / 35 | -38.92 / 9 | **0 / 0** |

The loser rows are flat across arms (-190.36 vs -190.87). The whole delta is one row: `Crash 1000` took **106**
closes for **+489.07** and now takes **74** for **+222.44**, and `Volatility 75` disappeared entirely.
`08.01`'s gain is Crash throughput, so the merged build's change is a throughput cut on the one instrument that pays.

### The lot floor is real but small; the gate that replaced it is not
- `[RISK-LOT-FLOOR]` fires **1,484** times in the merged window: `Jump 25` 502, `Jump 75` 490, `Crash 1000` 273,
  `GBPUSD` 127, `AUDUSD` 66, `Step` 26. Mean uplift is trivial - min-lot symbols `0.0097 -> 0.0100`,
  `Crash 1000` `0.1935 -> 0.2000` (3.4%), `Step` `0.0959 -> 0.1000`. So the uplift is essentially the old
  min-lot rounding, capped at 1.10x of the resolved size, and it does **not** explain the fill drop.
- What moved is the gate: pre-merge `[RISK-GATE-REJECT]` = **894 `final_lot_validation` + 142
  `symbol_budget_lot_cap` + 13 `correlation_reduce_below_min_lot`**; merged = **5 `final_lot_validation` + 99
  `correlation_reduce_below_min_lot`**, with `[INTENT-STAGE] scaled_lot_not_tradeable` **1,637** instead. The
  merged build converts "reject because the scaled lot is untradeable" into a trade at min lot - 1,637 candidates
  became 1,484 min-lot fills, which consumes daily budget on the small rows and leaves less room for the
  `Crash 1000` tickets that pay.
- `[ENTRY-GATE] cycle_send_cap` is 33 merged vs 34 pre-merge, so this is not a send-rate cap.

### The lot-floor uplift A/B: `InpMinLotRiskMultiplier=1.0` measured - neutral, do not ship
- `Tools\backtest_b300_floor1_w1.ini` (`08.01 -> 08.08`) and `_w3.ini` (`09.01 -> 09.08`), otherwise identical to
  `b299_cold` inis. With the cap at 1.0 the pipeline rejects any sub-min-lot scale instead of lifting it
  (`CandidateBuilder.mqh:593`, `RiskValidationPipeline.mqh:575`), which is how to test whether the uplift trades
  are the ones crowding out Crash.
Both arms cold, same build, only that input differs:

| window | factory (cap 3.0) | cap 1.0 | delta | fills f -> 1.0 | `Crash` closes f -> 1.0 |
|---|---|---|---|---|---|
| 08.01 | +31.72 (+0.317%) | **+74.02 (+0.740%)** | **+0.423 pp** | 215 -> 214 | 74 -> 78 |
| 09.01 | +198.79 (+1.988%) | **+142.47 (+1.425%)** | **-0.563 pp** | 218 -> 219 | 74 -> 72 |

Paired mean **-0.070 pp**, sd 0.72, t **-0.14**, 1/2 positive. The gate does fire - 1,209 rejects
`lot_floor_risk_multiplier` on `08.01`, 2,358 on `09.01` (about half of all validated candidates) - but the book
barely moves: fills change by one, and the two windows disagree on sign. **Conclusion: the min-lot uplift is inert
as a lever. It does not explain the August collapse and turning it off is not a gain.** The default stays at 3.0.

### Shipped: the universe is `Crash 1000 Index` only
- Five paired cold windows, same binary, only `InpSymbolsToTrade` changed: `+10.837 / +15.786 / +2.614 /
  +17.682 / +5.134 %` against the eight-symbol arm's `+0.317 / +9.178 / +1.988 / +6.724 / +3.970 %`.
- Arm mean **+10.41%**, sd 6.53 pp, t 3.56, 5/5 positive, worst **+2.614%**, worst drawdown 2.9%.
  Paired mean **+5.98 pp**, sd 4.94, **t 2.70**, 5/5 positive.
- Mechanism is throughput: 74 closes per window in the eight-symbol book, 157-186 with only the payer left, because
  the daily budget stops being spent on rows that net negative (-767.07 across 755 closes over the same five windows).
- `Core\Config\SharedEAInputs.mqh` `InpSymbolsToTrade = "Crash 1000 Index"` with the full table above it.
  Compile `OVERALL SUCCESS`, 0 errors / 0 warnings on all eight programs (root EA 58,463 ms).
- Cost accepted: one instrument, no ballast. Restore any row by naming it in the input.
- `InpAutoAddChartSymbol` is gone from the merged tree, so the universe is authoritative - one open item closes
  without a measurement.

## Earlier batches (archives)

| Range | File | What is actually in it |
|---|---|---|
| 170–299 | [`docs/changelogs_batch170-299.md`](docs/changelogs_batch170-299.md) | 108 numbered entries (170–281, 282–299) plus four unnumbered audit passes |
| 140–169 | [`docs/changelogs_batch102-169.md`](docs/changelogs_batch102-169.md) | 30 entries; file name says 102, content starts at 140 |
| 1–101 | [`docs/changelogs_old.md`](docs/changelogs_old.md) | 100 entries, complete for the range |

This file carries batch 300 and later only. Gaps are real, not lost content: **102–139 were never written as
numbered entries**, 198, 254, 257 and 280 are also absent, and the 140–169 archive holds a duplicated Batch 158
entry plus Batches 162–165 out of sequence at its end.
