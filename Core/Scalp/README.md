# Core/Scalp — Fast Scalp, Spike Hunter, Grid Recovery, ATR Scalping

35 files. Low-latency and specialized execution engines.

**Important:** All scalp entries pass through `CUnifiedRiskManager` pre-trade gating (AGENTS.md invariant #1 preserved). The fast-scalp engine is **off by default** (`InpEnableScalpEngine = false`, Batch 291).

---

## Fast Scalp Engine (`CFastScalpEngine`)

Tick-level signal evaluation via cached indicator values. Bypasses full consensus pipeline.

**Entry logic** (`CFastScalpSignal`):
- EMA 5/13 crossover on M1
- RSI(7) confirmation (refuses at <= 0.0 — no "no data" as "not overbought")
- Spread <= 0.30 × ATR cost gate
- One scalp per symbol; 180s rest after entry

**Files:**

| File | Purpose |
|------|---------|
| `CFastScalpEngine.mqh` | Main engine; async order execution via `OrderSendAsync()` |
| `CScalpSignalCache.mqh` | Per-symbol indicator cache (fixed array, 20 symbols) |
| `CFastScalpSignal.mqh` | Signal evaluation logic |
| `CFastScalpEntry.mqh` | Entry execution |
| `CFastScalpExit.mqh` | Exit logic (partial-close latch verified against broker volume) |
| `CFastScalpSizing.mqh` | Position sizing |
| `CFastScalpRiskBudget.mqh` | Risk budget tracking |
| `CFastScalpFilters.mqh` | Signal filters |
| `CFastScalpIndicators.mqh` | Slow-path indicator cache (1 slot, symbol tag + bar time + ATR + RSI) |
| `CFastScalpPositionTracker.mqh` | Position tracking |
| `CFastScalpTypes.mqh` | Type definitions |
| `CFastScalpAsyncTracker.mqh` | Async order tracking (`SScalpPendingAsync`) |

**Dual-path processing:**
- `OnTick()`: `ProcessScalpFastPath()` + safety loop
- `OnTimer()`: full consensus logic

---

## Spike Hunter (`CSpikeHunterEngine`)

3-layer spike detection for synthetic CFD indices:
- Layer 1: tick velocity ≥ 2.5× rolling average
- Layer 2: direction accumulation ≥ 12 consecutive ticks same direction
- Layer 3: ATR compression ≤ 60%
- Requires 2/3 confluence

**Symbol-aware direction:** PainX→SELL, GainX→BUY, Volatility→directional, Jump→momentum continuation

**Files:**

| File | Purpose |
|------|---------|
| `CSpikeHunterEngine.mqh` | Main engine; independent spike trades (magic offset 9000) |
| `CSpikeHunterDetector.mqh` | Detection logic |
| `CSpikeHunterDirection.mqh` | Direction mapping |
| `CSpikeHunterExecutor.mqh` | Execution through unified risk (fail-closed) |
| `CSpikeHunterAlerts.mqh` | Push notifications (throttled 120s) |
| `CSpikeHunterOverrides.mqh` | Per-family parameter overrides |
| `CSpikeHunterTypes.mqh` | Type definitions |

**Inputs:** `InpSpikeHunterSLAtrMult` (1.5), `InpSpikeHunterTPAtrMult` (3.0), `InpSpikeHunterMaxPositions` (3)

---

## Grid Recovery (`CGridRecoveryEngine`)

Grid recovery for mean-reverting synthetic families. Activates when Hurst < 0.45.

**Progression modes:** Modified Martingale (lot × 1.5^level), Fibonacci (lot × fib(level))

**Files:**

| File | Purpose |
|------|---------|
| `CGridRecoveryEngine.mqh` | Main engine; `ProcessTick()` driven |
| `CGridRecoveryExecution.mqh` | Entry/exit via `CTradeManager::OpenPosition` |
| `CGridRecoveryLevels.mqh` | Grid level calculation |
| `CGridRecoverySequence.mqh` | Progression sequence |
| `CGridRecoveryAtr.mqh` | ATR-based SL (1.5×) / TP (0.5× spacing) |
| `CGridRecoveryDrawdown.mqh` | Drawdown cap (15%) |
| `CGridRecoveryMetrics.mqh` | Metrics tracking |
| `CGridRecoveryTypes.mqh` | Type definitions |

**Status:** Dormant — orchestrator does not call `ProcessTick`. Fail-closed (requires initialized risk and trade managers).

---

## ATR Scalping (`CATRScalpingEngine`)

ATR-based scalping for between-spike trading on Jump, DEX, Hybrid families.

**Entry:** EMA fast/slow trend + RSI 30-70 + spread < 0.30×ATR

**SL/TP:** SL = 1.5×ATR, TP = 2.0×ATR

**Spike window avoidance:** Learns spike intervals from `CSpikeHunterEngine`; avoids trading `spikeWindowAvoidMinutes` (5) before expected spikes

**Files:**

| File | Purpose |
|------|---------|
| `CATRScalpingEngine.mqh` | Main engine |
| `CATRScalpEntry.mqh` | Entry logic |
| `CATRScalpExit.mqh` | Exit (partial-close latch tied to broker outcome) |
| `CATRScalpFilter.mqh` | Entry filters |
| `CATRScalpMetrics.mqh` | Metrics |
| `CATRScalpRegistry.mqh` | Symbol registry |
| `CATRScalpSignal.mqh` | Signal evaluation |
| `CATRScalpTypes.mqh` | Type definitions |

**Inputs:** `InpSpikeHunterSLAtrMult` (1.5), `InpSpikeHunterTPAtrMult` (3.0)

**Status:** Dormant — no orchestrator `ProcessTick` dispatch.
