# Core/Trading — Trade Execution, Attribution, and Order Management

14 files. Converts approved trade candidates into actual order sends, with full execution safety and attribution.

---

## Core Execution

### `CTradeManager` (`TradeManager.mqh`)
Converts approved intent into actual order send.

**Execution modes:**
- Synchronous market execution (default)
- Async via `OrderSendAsync()` when `InpScalpAsyncMode` enabled

**Safety checks:**
- Mandatory SL gate: rejects `stopLossPips <= 0.0`
- Hard pre-send spread gate: `InpMaxEntrySpreadPoints` (default 15000)
- Signal-price drift gate: `InpMaxEntryDriftPoints` (default 80)
- Configurable fill policy: `InpOrderFillingMode` (default `ORDER_FILLING_IOC`)
- Trade slippage: `InpTradeSlippagePoints` (default 50)
- Bounded retries for transient broker retcodes (`LOCKED`/`FROZEN`)
- One widened retry on `TRADE_RETCODE_INVALID_STOPS`
- Market hours check (blocks `SYMBOL_TRADE_MODE_DISABLED`, allows `SYMBOL_TRADE_MODE_CLOSEONLY`)

**Execution receipt:** `requestId`, retcode, requested/fill volume, request/fill price, slippage points, round-trip latency, retry count, avg fill price.

### `CTradeAttributionManager` (`TradeAttributionManager.mqh`)
- Prediction position mapping (prediction ID ↔ position ID)
- AI prediction position mapping with signal/time tracking
- AI pending request mapping
- Pending close profit accumulation
- NN diagnostics logging and self-test
- Cluster code utilities and trade comment building

---

## Other Trading Modules

| File | Purpose |
|------|---------|
| `ExecutionQualityTracker.mqh` | Execution quality metrics (total/filled/partial/rejected, slippage, latency, spread costs) |
| `PositionStateTracker.mqh` | Position state tracking |
| `TradeDescriptor.mqh` | Trade request descriptor |
| `TradeMgrAsyncExecutor.mqh` | Async order execution and reconciliation (quarantine, fill reconciliation) |
| `TradeMgrConfirmationQueue.mqh` | Order confirmation queue |
| `TradeMgrPreflight.mqh` | Pre-send validation (spread, drift, stops) — uses `EffectiveEntrySpreadLimit(symbol)` |
| `TradeMgrPricing.mqh` | Trade pricing calculations |
| `TradeMgrSymbolTradeRegistry.mqh` | Per-symbol trade registry |
| `TradeRetcodeClassifier.mqh` | Broker retcode classification |
| `TradeSpreadCostModel.mqh` | Round-trip spread cost model (corrected: `spread × (tickValue/tickSize) × point × volume`) |
| `TradeStatsTracker.mqh` | Trade statistics tracking |
| `TradeTypes.mqh` | Trade type enums and structs |

---

## Magic Number Authority

Magic ownership uses a **single formula** in `Core/Utils/MagicRange.mqh`:
- `CMagicRange::ComputeMax()` / `IsMagicOwned()`
- Process-global `ConfigureMagicOwnership()` / `IsMagicOwned()`
- Migrated from `CTradeManager`, `CPositionLifecycleManager`, `CPosLifecycleMagicFilter`, `CPositionMgrMagicFilter`, `CUnprotectedPositionTracker`, `CSyntheticSpikeMonitor`, `TradeJournal`
- Startup assertion: `ValidateMagicOwnershipCoverage()` proves largest offset (DERIV_UNKNOWN = 9999) is inside the window

**Magic offset table (Batch 102):**

| Offset | Engine/Family |
|--------|--------------|
| 7000 | ATR Scalping Engine |
| 8000 | Grid Recovery Engine |
| 9000 | Spike Hunter (CrashBoom base) |
| 9100–9900 | Per-family (Volatility, Step, Jump, DEX, MultiStep, Exponential, Hybrid, RangeBreak, SkewStep–SpotVolatility) |
