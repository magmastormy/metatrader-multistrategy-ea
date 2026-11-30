# Core/AI — AI Feature Pipeline and Model Management

9 files. AI feature vector building, ONNX pipeline, scaler, volatility regime model, and the validated native model contract.

---

## Files

| File | Class | Purpose |
|------|-------|---------|
| `AIFeatureVectorBuilder.mqh` | `CAIFeatureVectorBuilder` | Builds the 57-feature Python Bridge vector (54 base OHLCV/indicator + OFI tick context + spike-recovery context) |
| `AIPerformanceFeedback.mqh` | `CAIPerformanceFeedback` | AI performance feedback and retraining request persistence |
| `FeaturePipelineONNX.mqh` | `CFeaturePipelineONNX` | ONNX feature pipeline |
| `IFeaturePipeline.mqh` | `IFeaturePipeline` | Feature pipeline interface |
| `NNModelStorage.mqh` | `CNNModelStorage` | Neural network checkpoint storage (atomic, 128-bit checksum) |
| `NativeModelContract.mqh` | `CNativeModelContract` | Validates the native `60 x 70` ONNX artifact, feature profile, and integrity metadata |
| `ONNXInitManager.mqh` | `CONNXInitManager` | ONNX initialization manager |
| `PipelineScaler.mqh` | `CPipelineScaler` | Feature scaler (StandardScaler/RobustScaler format; feature-count-prefixed binary) |
| `VolatilityRegimeModel.mqh` | `CVolatilityRegimeModel` | Volatility regime model |

---

## Feature Contracts

### Python Bridge (57 features)

| Range | Description |
|-------|-------------|
| 0–54 | Original OHLCV/indicator-derived contract |
| 55 | Tick-level Order Flow Imbalance (OFI) context |
| 56 | Synthetic spike-recovery context (time since last spike, normalized; defaults to 1.0) |

The Python Bridge uses this projected contract. It is not native ONNX parity.

### Native ONNX (70 features)

`TrainingDataExporter.mq5` exports the native 70-feature contract with tick-derived OFI and spike context. The native adapter requires an exact `[1, 60, 70]` input tensor and `[1, 3]` output logits, bound to the exported feature profile and scaler bytes. `Python/data_pipeline.py` prefers the exported `feature_00..feature_69` columns and rejects raw OHLCV substitutes for this target.

The exporter uses the exact configured 13-symbol universe and a hard aggregate cap of `40,000,000,000` bytes. Temporary per-symbol H1 charts synchronize broker history; newest-first chunk round-robin gives every available symbol recent coverage before older synthetic tick history is exhausted. Missing history remains explicit in the manifest and is never replaced with another symbol.

---

## Scaler

`CPipelineScaler` reads the feature-count-prefixed scaler format used by StandardScaler and RobustScaler exports. It requires exact runtime feature width and binds the complete scaler file bytes to the native contract. Deploy the validated model, scaler, contract, and metadata together, then reinitialize the EA after updates.
