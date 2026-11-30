# Core/Engines — Mathematical and Market Analysis Engines

43 files. Mathematical engines for regime detection, trend analysis, volatility, structure, order flow, and mean reversion.

---

## Regime & Trend

| File | Class | Purpose |
|------|-------|---------|
| `CHurstEngine.mqh` | `CHurstEngine` | Fractal persistence via variance-time Hurst exponent; regime classification (H>0.5 trending, H≈0.5 random, H<0.5 mean-reverting) |
| `CRegimeEngine.mqh` | `CRegimeEngine` | Market regime detection with confidence (0–1) and stability bars; confirmed state requires 3+ bars |
| `CRegimeComposite.mqh` | — | Composite regime from multiple engines |
| `CRegimeFault.mqh` | — | Regime fault detection |
| `CRegimeHandles.mqh` | — | Regime indicator handle management |
| `CRegimeSpread.mqh` | — | Regime spread analysis |
| `CRegimeTelemetry.mqh` | — | Regime telemetry logging (`[REGIME-STATE]`) |
| `CRegimeTypes.mqh` | — | Regime type enums |
| `CRegimeVolatility.mqh` | — | Regime volatility classification |
| `CTrendEngine.mqh` | `CTrendEngine` | Trend strength and direction; EMA/MA analysis |
| `CTrendADX.mqh` | `CTrendADX` | ADX-based trend analysis |
| `CTrendMath.mqh` | — | EMA fallback series calculation (newest-first) |
| `CTrendMTF.mqh` | — | Multi-timeframe trend |
| `CTrendReadiness.mqh` | — | Trend readiness checking |
| `CTrendRegime.mqh` | — | Trend regime classification |
| `CTrendStrength.mqh` | — | Trend strength scoring |
| `CTrendTypes.mqh` | — | Trend type enums |

---

## Volatility & Structure

| File | Class | Purpose |
|------|-------|---------|
| `CVolatilityEngine.mqh` | `CVolatilityEngine` | ATR calculation and validation; `ValidateAtrCalculation()` runtime test |
| `CVolatilityTargeting.mqh` | — | Volatility-targeting position sizing |
| `CStructureEngine.mqh` | `CStructureEngine` | Market structure detection |
| `CStructureBOSCHoCH.mqh` | — | BOS/CHOCH detection (edge-triggered since Batch 158) |
| `CStructureLiquidity.mqh` | — | Structure liquidity analysis |
| `CStructureScore.mqh` | — | Structure scoring |
| `CStructureSwing.mqh` | — | Swing point detection |
| `CStructureTypes.mqh` | — | Structure type enums |

---

## Signal & Flow

| File | Class | Purpose |
|------|-------|---------|
| `COrderFlowImbalanceEngine.mqh` | `COrderFlowImbalanceEngine` | Proxy OFI from tick classification at 3 time scales; Welford z-score normalization; directional confirmation filter |
| `COrnsteinUhlenbeckEngine.mqh` | `COrnsteinUhlenbeckEngine` | Mean-reversion speed via OLS regression; OU-adjusted z-scores; half-life estimation |
| `CChangepointDetector.mqh` | `CChangepointDetector` | Changepoint detection |
| `CFamilyStrategyWeightMatrix.mqh` | `CFamilyStrategyWeightMatrix` | Per-Deriv-family cluster weight multipliers |
| `CFibConfluence.mqh` | `CFibConfluence` | Fibonacci confluence scoring (merged into S/R) |
| `CKalmanMeanReversion.mqh` | `CKalmanMeanReversion` | Kalman filter for mean reversion |
| `CLiquidityEngine.mqh` | `CLiquidityEngine` | Liquidity analysis |
| `CMarketAnalysis.mqh` | `CMarketAnalysis` | Market analysis aggregation |
| `CMarketAnalysisIndicators.mqh` | — | Market analysis indicators |
| `CMarketAnalysisMetricCache.mqh` | — | Metric caching |
| `CMarketAnalysisMetrics.mqh` | — | Metric computation |
| `CMarketAnalysisRegime.mqh` | — | Regime detection for market analysis |
| `CMarketAnalysisSymbolProfile.mqh` | — | Symbol profile for market analysis |
| `CMarketAnalysisTypes.mqh` | — | Market analysis type enums |
| `CSessionWeightManager.mqh` | `CSessionWeightManager` | Session-aware sizing and thresholds (Asian/London/NY/Weekend) |
| `CSkewStepAnalyzer.mqh` | `CSkewStepAnalyzer` | Skew step index phase detection (200-step rolling buffer) |

---

## Engine Injection

Engines are injected into strategies after registration, in `InitializeEnterpriseManagers`:
- Hurst (+VPIN) → Trend, Support/Resistance, Mean Reversion
- OU (+Python bridge) → Statistical Arbitrage
- VPIN/OFI → Strategy manager

Reported per symbol by `[WIRE-STATUS]` since Batch 211.
