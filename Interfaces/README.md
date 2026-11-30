# Interfaces — Strategy and AI Contracts

This directory contains the pure interface definitions that all strategies and AI adapters must implement. These interfaces define the contract between the strategy layer and the consensus/execution engine.

---

## Files

| File | Purpose |
|------|---------|
| `IStrategy.mqh` | Base strategy interface — `GetSignal()`, `Init()`, `OnNewBar()`, `GetType()`, weight and confidence management |
| `IAIStrategy.mqh` | AI strategy interface extending `IStrategy` — adds `GetUncertainty()`, `IsModelHealthy()`, `IsTraining()`, `GetTrainingSteps()`, temperature control, regime state, checkpoint save/load |

---

## IStrategy — Base Contract

Every strategy (indicator-based or AI) derives from `IStrategy`. Key methods:

| Method | Purpose |
|--------|---------|
| `GetSignal()` | Returns the strategy's trading signal (BUY/SELL/NONE) with confidence — the single authoritative call per evaluation cycle |
| `Init()` | One-time initialization; reads strategy construction inputs via `ConfigureBeforeInit()` |
| `OnNewBar()` | Prepares per-bar state only; state-refresh, does not emit signals |
| `GetType()` | Pure virtual — returns `STRATEGY_*` enum value; must match catalog row's `registryType` |
| Weight management | `SetWeight()`, `GetWeight()` — voted weight in consensus |

### Identity Rules

A strategy has **four identities that must agree**:

1. **Catalog row** — `SStrategyDefinition` row in `StrategyCatalog.mqh` (name, kind, weight, registryType, siIndex)
2. **Class `GetType()` override** — must return the same `STRATEGY_*` value as the catalog row's `registryType`
3. **Enable flag** — `InpEnable<Name>` in root `.mq5` files, written to `config.enable<Name>`
4. **Weight input** — `InpWeight<Name>` in root `.mq5` files, written to `config.weight<Name>`

---

## IAIStrategy — AI Extension

Extends `IStrategy` with AI-specific capabilities:

| Method | Purpose |
|--------|---------|
| `GetUncertainty()` | Model uncertainty (0 = certain, 1 = uncertain) |
| `IsModelHealthy()` | Model health status check |
| `IsTraining()` | Online training status |
| `GetTrainingSteps()` | Training step counter |
| `GetTemperature()` / `SetTemperature()` | Confidence calibration control (range [0.1, 10.0]) |
| `GetRegimeState()` | Current market regime (-1 to 3) |
| `SaveCheckpoint()` | Force checkpoint save |
| `GetLastLoadStatus()` | Diagnostics string |

All four AI adapters (Neural Network, Transformer, Ensemble, ONNX) implement `IAIStrategy`.

---

## Adding a New Strategy

A strategy needs exactly five facts (see `SYSTEM_STRUCTURE.md` §2.2.2):

1. `Strategies/<Name>.mqh` defining a class derived from `IStrategy` (or `IAIStrategy` for AI)
2. `#include` in `StrategyCatalog.mqh` tagged `// [CAT:<Name>]`
3. `CATALOG_SIMPLE_CREATOR(CatCreate_<Name>, C<Name>)` on the next line
4. One `CatalogAdd()` row in the catalog carrying enable slot, timeframe-config slot, registry enum, and default weight
5. `InpEnable<Name>` / `InpWeight<Name>` in each root `.mq5`, plus a `case` in `COrchestratorStrategyFlagBuilder::ConfigEnableForSlot`
