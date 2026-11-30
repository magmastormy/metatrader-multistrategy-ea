# AIModules — Machine Learning Components

This directory contains the neural network and machine learning infrastructure for the Multi-Strategy Autonomous EA. These modules are **symbol-scoped** and cache results per bar. Disabled adapters are not instantiated into runtime.

---

## File Inventory

| File | Purpose |
|------|---------|
| `AIConfig.mqh` | AI configuration constants and defaults (barrier geometry, label horizons, default weights) |
| `CNeuralCheckpointManager.mqh` | Atomic checkpoint save/load with 128-bit hash validation; rejects corrupted checkpoints |
| `CNeuralCore.mqh` | Core neural operations: activations (ReLU), softmax with temperature, cross-entropy loss, gradient computation and clipping |
| `CNeuralTrainingDataManager.mqh` | Training examples and barrier buffer management (SMTrainingExample, SMBarrierEntry); expired-label resolution scanning |
| `EnsembleMetaLearner.mqh` | Aggregates model class probabilities via `GetPredictions()`; ridge meta-learner for stacking CatBoost/XGBoost/LightGBM outputs |
| `MetaLabeler.mqh` | Triple-barrier label generation with stop-first tie-break; deterministic weight seeding per instance |
| `NeuralNetworkStrategy.mqh` | MT5-native neural network strategy adapter; 4-layer feedforward (70→32→16→8→3), ReLU hidden layers, softmax temperature 1.0 |
| `NextGenStrategyBrain.mqh` | Local feature brain / Universal Transformer; not a direct live voter; exposes dashboard-safe readiness/runtime-mode state |
| `OnnxBrain.mqh` | Python-trained ONNX model executed natively inside MT5 as a live voter; loads paired scaler (`scaler.bin`) before inference |
| `TransformerBrain.mqh` | Multi-scale attention model with per-head scaling, time window sizes, and learning rates; 10-class pattern classifier head |
| `UncertaintyQuantifier.mqh` | Model uncertainty quantification; conformal prediction quantiles; rolling uncertainty windows |
| `UniversalTransformerService.mqh` | Shared transformer encoder bootstrap; symbol embedding system (learnable 32-dimensional embeddings); automatic symbol classification (Forex/Crypto/Synthetic) |

---

## Architecture

### Runtime Topology

```
CAIEngine (runtime owner)
├── Symbol-scoped AI adapters (implement IAIStrategy)
│   ├── Neural Network adapter  → MT5-native live voter
│   ├── Transformer adapter     → MT5-native live voter
│   ├── Ensemble adapter        → MT5-native live voter
│   ├── ONNX adapter            → MT5-native live voter (Python-trained)
│   └── Python Bridge adapter   → optional live voter when enabled and healthy
├── CNextGenStrategyBrain       → local feature brain (not a direct live voter)
└── UniversalTransformerService → shared transformer bootstrap (lazy-safe)
```

### Feature Contracts

| Deployment | Input | Feature source |
|------------|-------|----------------|
| Python Bridge AI | `60 x 57` | Shared base projection from `CAIFeatureVectorBuilder` |
| MT5 local ONNX | `[1,60,70] -> [1,3]` | Native 70-feature sequence from MT5 |
| MT5-native neural/transformer training | 70-feature vector | Native feature builder |

**Features 0-54:** original OHLCV/indicator-derived contract.

- `30-34`: historical log returns normalized by the ATR at the same historical bar before lagging
- `43`: lagged MACD histogram normalized by the corresponding historical ATR
- `48`: close versus SMA50, normalized by ATR14

**Feature 55:** tick-level Order Flow Imbalance context.
**Feature 56:** normalized time since the last synthetic spike, defaulting to `1.0` elsewhere.
**Features 57-64:** candlestick pattern features.
**Features 65-67:** stochastic zone, signal, and slope.
**Feature 68:** RSI regime zone.
**Feature 69:** normalized MACD histogram slope.

`TrainingDataExporter.mq5` exports the full 70-feature contract. Training accepts contiguous `feature_00..feature_69` columns only when the local ONNX target explicitly requests width 70. Raw OHLCV cannot reconstruct native tick-derived features and is rejected for that target. The Python Bridge uses a 57-feature projection; unavailable native tick context is replaced by explicit defaults and is not represented as native parity.

### Scaler Contract

Final scaling fits each feature across all training samples and timesteps, preserving the feature axis. CPCV fold scalers fit only raw outer-training features. The paired local ONNX scaler (`scaler.bin`) contains:

1. `int32 n_features`
2. One mean and one scale per feature

Missing, malformed, or wrong-width scaler parameters disable ONNX inference.

### Checkpoint Format

Written by `SaveCheckpointAtomic` and read by `LoadCheckpoint`. Validates magic `1313758027`, version `8`, symbol string match, timeframe match, then reads in order:

| Field | Type |
|-------|------|
| magic, version | int32 × 2 |
| symbol | int32 length + UTF-16 code units |
| timeframe | int32 |
| timestamp | int64 |
| onlineTraining, selfLabeling, sampleIntervalSec, checkpointEveryLabeled | int32 × 4 |
| epoch | int32 |
| lastLoss | float64 |
| trainingSteps, checkpointWrites, totalObservations, tradeLinkedLabels | int32 × 4 |
| resolvedLabelCount, featureCount | int64 × 2 |
| normalizationReady | int32 |
| adamStep | int64 |
| featureMean[70], featureM2[70] | float64 × 140 |
| adamM[2963], adamV[2963] | float64 × 5926 |
| W1[70][32], W2[32][16], W3[16][8], W4[8][3] | float64 × 2904 |
| B1[32], B2[16], B3[8], B4[3] | float64 × 59 |
| trainCount | int32 |
| per sample: labelClass, time, linkedToTrade, predictionId, signalConfidence, inputs[70], metaInput[] | mixed |

**Network**: 70 → 32 → 16 → 8 → 3, ReLU hidden layers, softmax temperature 1.0. Parameter count: **2,963**. Class convention: **0 = HOLD, 1 = BUY, 2 = SELL**.

---

## Integration with EA

AI adapters are registered registry-driven and **active-only**: disabled adapters do not enter manager pools, orchestrator identity maps, or weight summaries. Each adapter implements `IAIStrategy` extending `IStrategy`, exposing:

- `GetUncertainty()` — model uncertainty (0 = certain, 1 = uncertain)
- `IsModelHealthy()` — model health check
- `IsTraining()` — online training status
- `GetTrainingSteps()` — training step counter
- `GetTemperature()` / `SetTemperature()` — confidence calibration
- `GetRegimeState()` — current market regime (-1 to 3)
- `SaveCheckpoint()` — force checkpoint save
- `GetLastLoadStatus()` — diagnostics string

---

## Known Limitations (from REMAINING_WORK.md)

- **Item 7**: H11 in-terminal label scan chronology — bar shift order and hard 500-bar cap unverified
- **Item 8**: H12 consensus weight baseline needs time-based decay and safer keys (CRC32-based key suggested)
- **Item 30**: External LLM endpoint defaults removed — enabling LLM with no endpoint fails closed
