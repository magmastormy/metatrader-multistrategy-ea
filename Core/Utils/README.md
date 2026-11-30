# Core/Utils — Utilities, Logging, Error Handling, Python Bridge

35 files. Cross-cutting utilities used across all Core subdomains.

---

## Logging

| File | Class | Purpose |
|------|-------|---------|
| `CStructuredLogger.mqh` | `CStructuredLogger` | Structured logging with correlation IDs |
| `CJsonLogger.mqh` | `CJsonLogger` | JSON log output |
| `CDiagnosticsLogger.mqh` | `CDiagnosticsLogger` | Diagnostics logging |
| `CSubsystemLogger.mqh` | `CSubsystemLogger` | Per-subsystem logging (drawing stats go here, not terminal journal) |
| `CLogMacros.mqh` | — | Logging macros (`FMT_*`, `LOG_IF` gated by `g_logLevel`/`InpLogLevel`) |

---

## Error Handling

| File | Class | Purpose |
|------|-------|---------|
| `CErrorHandling.mqh` | `CEnhancedErrorHandler` | Error handling with aggregation and configurable verbosity |
| `CErrorHandlingCore.mqh` | — | Core error handling |
| `CErrorHandlingFormat.mqh` | — | Error formatting |
| `CErrorHandlingHealth.mqh` | — | Error health checks |
| `CErrorHandlingReport.mqh` | — | Error reporting |
| `CErrorHandlingRetry.mqh` | — | Retry logic |
| `CErrorHandlingTypes.mqh` | — | Error type definitions |

---

## Python Bridge

| File | Class | Purpose |
|------|-------|---------|
| `CPythonBridge.mqh` | `CPythonBridge` | HTTP-based communication with Python server (FastAPI on `127.0.0.1:8000`) |
| `CPyBridgeTransport.mqh` | `CPyBridgeTransport` | Transport layer |
| `CPyBridgeProtocol.mqh` | `CPyBridgeProtocol` | Protocol definition |
| `CPyBridgeTypes.mqh` | — | Type definitions (`ENUM_PYTHON_BRIDGE_STATE`) |
| `CPyBridgeRequests.mqh` | — | Request building |
| `CPyBridgeHealth.mqh` | — | Health monitoring (`GET /heartbeat`) |

**Connection states:** `DISCONNECTED`, `CONNECTING`, `CONNECTED`, `ERROR`

**Endpoints:** `POST /predict`, `GET /health`, `GET /heartbeat`, `GET /version`, `GET /families`, `GET /family/{family_id}`

---

## Instruments & Symbol Detection

| File | Purpose |
|------|---------|
| `CInstruments.mqh` | `Instruments.mqh` — Symbol detection: Forex, Metals, Indices, Energies, Deriv families (13+ detection functions) |
| `CMagicRange.mqh` | `CMagicRange` — Magic number ownership: `IsMagicOwned()`, `ComputeMax()`, single formula for all ownership predicates |
| `CEAClock.mqh` | `CEAClock` — Deterministic clock: `TimeCurrent()*1000` under `MQL_TESTER`, `GetTickCount()` live |
| `CIntentTrace.mqh` | `CIntentTrace` — Trade intent tracing |
| `CRankingMatrix.mqh` | `CRankingMatrix` — Candidate ranking matrix |
| `CRiskMath.mqh` | `CRiskMath` — Risk math helpers (`RiskPercentToFraction`, `FractionToRiskPercent`, `ClampRiskPercentGlobal`) |
| `CSessionManager.mqh` | `CSessionManager` — Session management |
| `CSignalGuards.mqh` | `CSignalGuards` — Signal guards (stop, RR, spread checks per strategy) |
| `CTradeJournal.mqh` | `CTradeJournal` — Trade journaling |

---

## Enums & Common Types

| File | Purpose |
|------|---------|
| `CEnums.mqh` | Central enum definitions (`ENUM_EA_MODE`, `ENUM_RISK_TIER`, `ENUM_STRATEGY_INDEX`, `ENUM_STRATEGY_TYPE`, `ENUM_VOLATILITY_DIRECTION`, `ENUM_ASSET_CLASS`, `ENUM_DERIV_FAMILY`, etc.) |
