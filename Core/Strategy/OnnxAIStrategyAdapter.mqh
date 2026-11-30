// OnnxAIStrategyAdapter.mqh
// Symbol-scoped ONNX AI strategy adapter
#property strict

#ifndef CORE_STRATEGY_ONNX_AI_STRATEGY_ADAPTER_MQH
#define CORE_STRATEGY_ONNX_AI_STRATEGY_ADAPTER_MQH

#include "../../Interfaces/IStrategy.mqh"
#include "../../Interfaces/IAIStrategy.mqh"
#include "../../AIModules/OnnxBrain.mqh"
#include "../AI/AIFeatureVectorBuilder.mqh"
#include "../AI/IFeaturePipeline.mqh"
#include "../AI/FeaturePipelineONNX.mqh"

class COnnxAIStrategyAdapter : public IAIStrategy
{
private:
    COnnxBrain      m_brain;
    uchar           m_modelBuffer[];
    string          m_symbol;
    ENUM_TIMEFRAMES m_timeframe;
    bool            m_enabled;
    double          m_weight;
    datetime        m_lastSignalTime;
    datetime        m_cacheBarTime;
    datetime        m_cacheRefreshTime;
    bool            m_hasCachedSignal;
    ENUM_TRADE_SIGNAL m_cachedSignal;
    double          m_cachedConfidence;
    string          m_lastDecisionReasonTag;
    double          m_minConfidence;
    string          m_scalerWatchPath;
    string          m_modelContractPath;
    ulong           m_boundScalerHash;
    ulong           m_voteCount;
    ulong           m_buyVotes;
    ulong           m_sellVotes;
    ulong           m_noneVotes;
    datetime        m_lastVoteLogTime;
    datetime        m_voteWindowStart;  // Rolling vote window start time

    // Feature pipeline for centralized feature engineering
    CFeaturePipelineONNX* m_featurePipeline;
    bool              m_ownsPipeline;

    // Direction calibration rolling window (last 20 predictions)
    int  m_directionWindow[20];  // 1=BUY, -1=SELL, 0=NONE
    int  m_directionWindowIdx;   // Circular buffer index
    int  m_directionWindowCount; // Number of filled slots (0..20)
    uint m_lastCalibrationWarningTick;  // Throttle calibration warning logs (GetTickCount-based, Issue 12.3)
    int  m_consecutiveBiasedVotes;  // Consecutive degenerate-vote counter
    datetime m_lastNoSignalDiagTime; // Throttle NO_SIGNAL diagnostic logs

    // Configurable direction calibration parameters
    int  m_calibrationWindowSize;    // Window size for direction calibration (default 20)
    double m_calibrationRatioThreshold; // Ratio threshold for degenerate detection (default 0.70)
    int  m_minDirectionalCount;      // Minimum directional signals needed (default 5)

    bool IsValidConfidence(const double conf) const
    {
        return (conf == conf) && (MathAbs(conf) < 1e308) && conf >= 0.0 && conf <= 1.0;
    }

    bool ValidateModelBundle(const string context)
    {
        CNativeModelContract contract;
        if(contract.Load(m_modelBuffer, m_brain.GetModelHash(), m_scalerWatchPath, m_modelContractPath))
        {
            m_boundScalerHash = contract.GetScalerHash();
            return true;
        }
        string reason = contract.GetReason();
        PrintFormat("[ONNX-CONTRACT] %s rejected | %s | model=%s scaler=%s contract=%s",
                    context, reason, m_symbol, m_scalerWatchPath, m_modelContractPath);
        return false;
    }

    void RecordDirectionPrediction(ENUM_TRADE_SIGNAL signal)
    {
        int dirValue = 0;
        if(signal == TRADE_SIGNAL_BUY) dirValue = 1;
        else if(signal == TRADE_SIGNAL_SELL) dirValue = -1;

        m_directionWindow[m_directionWindowIdx] = dirValue;
        m_directionWindowIdx = (m_directionWindowIdx + 1) % 20;
        if(m_directionWindowCount < 20)
            m_directionWindowCount++;

        // Check and log degenerate detection
        if(IsDirectionDegenerate())
        {
            m_consecutiveBiasedVotes++;
            uint currentTick = GetTickCount();
            if(m_lastCalibrationWarningTick == 0 || (currentTick - m_lastCalibrationWarningTick) >= 60000)
            {
                int buyCount = 0, sellCount = 0;
                for(int i = 0; i < m_directionWindowCount; i++)
                {
                    if(m_directionWindow[i] == 1) buyCount++;
                    else if(m_directionWindow[i] == -1) sellCount++;
                }
                double windowBuyRatio = (double)buyCount / (double)m_directionWindowCount;
                double windowSellRatio = (double)sellCount / (double)m_directionWindowCount;
                int directionalCount = buyCount + sellCount;
                double dirBuyRatio = (directionalCount > 0) ? (double)buyCount / (double)directionalCount : 0.0;
                double dirSellRatio = (directionalCount > 0) ? (double)sellCount / (double)directionalCount : 0.0;
                PrintFormat("[AI-CALIBRATION-WARNING] Model degenerate: window_buy=%.2f, window_sell=%.2f, dir_buy=%.2f, dir_sell=%.2f, consecutive=%d | %s",
                           windowBuyRatio, windowSellRatio, dirBuyRatio, dirSellRatio, m_consecutiveBiasedVotes, m_symbol);
                m_lastCalibrationWarningTick = currentTick;
            }
        }
        else
        {
            m_consecutiveBiasedVotes = 0;
        }
    }

    void LogVoteHeartbeat()
    {
        datetime now = TimeCurrent();
        if(m_lastVoteLogTime == 0 || (now - m_lastVoteLogTime) >= 10)
        {
            PrintFormat("[AI-VOTE][ONNX] %s | votes=%I64u | buy=%I64u | sell=%I64u | none=%I64u | conf=%.3f | reason=%s",
                        m_symbol, m_voteCount, m_buyVotes, m_sellVotes, m_noneVotes, m_cachedConfidence, m_lastDecisionReasonTag);
            m_lastVoteLogTime = now;
        }
    }

public:
    COnnxAIStrategyAdapter(const uchar &modelBuffer[])
    {
        ArrayCopy(m_modelBuffer, modelBuffer);
        m_symbol = "";
        m_timeframe = PERIOD_CURRENT;
        m_enabled = true;
        m_weight = 2.0;
        m_lastSignalTime = 0;
        m_cacheBarTime = 0;
        m_cacheRefreshTime = 0;
        m_hasCachedSignal = false;
        m_cachedSignal = TRADE_SIGNAL_NONE;
        m_cachedConfidence = 0.0;
        m_lastDecisionReasonTag = "ONNX_UNSET";
        m_minConfidence = 0.50;
        m_scalerWatchPath = "Resources\\scaler.bin";
        m_modelContractPath = "Resources\\model.contract.txt";
        m_boundScalerHash = 0;
        m_voteCount = 0;
        m_buyVotes = 0;
        m_sellVotes = 0;
        m_noneVotes = 0;
        m_lastVoteLogTime = 0;
        m_voteWindowStart = TimeCurrent();
        m_directionWindowIdx = 0;
        m_directionWindowCount = 0;
        m_lastCalibrationWarningTick = 0;
        m_consecutiveBiasedVotes = 0;
        m_lastNoSignalDiagTime = 0;
        m_featurePipeline = NULL;
        m_ownsPipeline = false;
        // Initialize configurable calibration parameters
        m_calibrationWindowSize = 20;
        m_calibrationRatioThreshold = 0.70;
        m_minDirectionalCount = 5;
        ArrayInitialize(m_directionWindow, 0);
    }

    virtual ~COnnxAIStrategyAdapter() {}

    virtual bool Init(const string symbol,
                      const ENUM_TIMEFRAMES timeframe,
                      void* tradeManagerPtr,
                      void* positionSizerPtr,
                      void* unifiedRiskManagerPtr = NULL) override
    {
        m_symbol = symbol;
        m_timeframe = timeframe;
        m_cacheBarTime = 0;
        m_cacheRefreshTime = 0;
        m_hasCachedSignal = false;
        m_cachedSignal = TRADE_SIGNAL_NONE;
        m_cachedConfidence = 0.0;
        if(!m_brain.IsLoaded() && !m_brain.Init(m_modelBuffer))
        {
            m_lastDecisionReasonTag = "ONNX_MODEL_UNAVAILABLE";
            return false;
        }
        if(!ValidateModelBundle("Init"))
        {
            m_lastDecisionReasonTag = "ONNX_MODEL_CONTRACT_INVALID";
            return false;
        }
        if(m_featurePipeline == NULL)
        {
            m_featurePipeline = new CFeaturePipelineONNX(m_scalerWatchPath);
            m_ownsPipeline = true;
        }
        if(m_featurePipeline == NULL || !m_brain.IsLoaded() ||
           !m_featurePipeline.IsReady() ||
           m_featurePipeline.GetScalerHash() != m_boundScalerHash)
        {
            m_lastDecisionReasonTag = "ONNX_INITIALIZATION_FAILED";
            return false;
        }
        m_lastDecisionReasonTag = "ONNX_INITIALIZED";
        return true;
    }

    virtual void Deinit(void) override
    {
        m_brain.Deinit();

        // Clean up feature pipeline
        if(m_ownsPipeline && m_featurePipeline != NULL)
        {
            delete m_featurePipeline;
            m_featurePipeline = NULL;
        }

        m_lastDecisionReasonTag = "ONNX_DEINIT";
    }

    // Initialize AI model with symbol/timeframe/risk manager after factory creation
    virtual bool InitializeAI(const string symbol, const ENUM_TIMEFRAMES timeframe, void* unifiedRiskManager) override
    {
        if(!m_brain.IsLoaded() && !m_brain.Init(m_modelBuffer))
        {
            if(ArraySize(m_modelBuffer) <= 0)
                PrintFormat("[ONNX] %s | no model bytes supplied | g_onnxModel is empty, so the strategy cannot load a session regardless of the model file", symbol);
            else
                PrintFormat("[ONNX] %s | model bytes present (%d) but session initialization failed | expected_shape=[1,%d,%d]",
                            symbol, ArraySize(m_modelBuffer), ONNX_SEQ_LEN, ONNX_FEAT_DIM);
            m_lastDecisionReasonTag = "ONNX_AI_INIT_FAILED";
            return false;
        }
        if(!m_brain.IsLoaded())
        {
            m_lastDecisionReasonTag = "ONNX_AI_INIT_FAILED";
            return false;
        }
        if(!ValidateModelBundle("InitializeAI"))
        {
            m_lastDecisionReasonTag = "ONNX_MODEL_CONTRACT_INVALID";
            return false;
        }
        if(m_featurePipeline == NULL)
        {
            m_featurePipeline = new CFeaturePipelineONNX(m_scalerWatchPath);
            m_ownsPipeline = true;
        }
        if(m_featurePipeline == NULL || !m_brain.IsLoaded() ||
           !m_featurePipeline.IsReady() ||
           m_featurePipeline.GetScalerHash() != m_boundScalerHash)
        {
            m_lastDecisionReasonTag = "ONNX_FEATURE_PIPELINE_UNAVAILABLE";
            return false;
        }
        m_symbol = symbol;
        m_timeframe = timeframe;
        m_lastDecisionReasonTag = "ONNX_AI_INITIALIZED";
        return true;
    }

    virtual ENUM_TRADE_SIGNAL GetSignal(double &confidence) override
    {
        confidence = 0.0;

        datetime now = TimeCurrent();
        if(now - m_voteWindowStart >= 86400)
        {
            m_voteCount = 0;
            m_buyVotes = 0;
            m_sellVotes = 0;
            m_noneVotes = 0;
            m_voteWindowStart = now;
            PrintFormat("[AI-VOTE][ONNX] %s | Rolling vote window reset after 24h", m_symbol);
        }

        if(!m_enabled || !m_brain.IsLoaded())
        {
            m_voteCount++;
            m_noneVotes++;
            m_lastDecisionReasonTag = "ONNX_DISABLED_OR_UNAVAILABLE";
            LogVoteHeartbeat();
            return TRADE_SIGNAL_NONE;
        }

        datetime currentBarTime = (m_symbol == "") ? 0 : iTime(m_symbol, m_timeframe, 0);
        datetime cacheNow = TimeCurrent();
        if(m_hasCachedSignal && currentBarTime > 0 && currentBarTime == m_cacheBarTime)
        {
            confidence = m_cachedConfidence;
            LogVoteHeartbeat();
            return m_cachedSignal;
        }

        m_voteCount++;
        double sequence[];
        if(m_featurePipeline == NULL ||
           !m_featurePipeline.BuildSequence(m_symbol, m_timeframe, sequence, ONNX_SEQ_LEN))
        {
            m_noneVotes++;
            m_lastDecisionReasonTag = "ONNX_FEATURES_UNAVAILABLE";
            LogVoteHeartbeat();
            return TRADE_SIGNAL_NONE;
        }

        m_brain.SetSequence(sequence, ArraySize(sequence));

        // Gate on readiness FIRST (buffer not yet full = warmup, not an error).
        // Only attempt inference once the rolling window is full; a failure
        // after that is a genuine OnnxRun / handle error.
        if(!m_brain.IsReady())
        {
            m_noneVotes++;
            m_lastDecisionReasonTag = "ONNX_WARMING_UP";
            LogVoteHeartbeat();
            return TRADE_SIGNAL_NONE;
        }

        if(!m_brain.RunInference())
        {
            m_noneVotes++;
            m_lastDecisionReasonTag = "ONNX_INFERENCE_FAILED";
            LogVoteHeartbeat();
            return TRADE_SIGNAL_NONE;
        }

        int onnxSignal = m_brain.GetSignal();
        confidence = m_brain.GetConfidence();

        // Validate confidence value
        if(!IsValidConfidence(confidence))
        {
            m_noneVotes++;
            m_lastDecisionReasonTag = "ONNX_INVALID_CONFIDENCE";
            LogVoteHeartbeat();
            return TRADE_SIGNAL_NONE;
        }

        ENUM_TRADE_SIGNAL signal = TRADE_SIGNAL_NONE;
        if(onnxSignal == 2 && confidence >= m_minConfidence)
            signal = TRADE_SIGNAL_BUY;
        else if(onnxSignal == 0 && confidence >= m_minConfidence)
            signal = TRADE_SIGNAL_SELL;

        m_cachedSignal = signal;
        m_cachedConfidence = (signal == TRADE_SIGNAL_NONE) ? 0.0 : confidence;
        m_cacheBarTime = currentBarTime;
        m_cacheRefreshTime = cacheNow;
        m_hasCachedSignal = true;

        if(signal == TRADE_SIGNAL_BUY)
        {
            m_buyVotes++;
            m_lastSignalTime = TimeCurrent();
            m_lastDecisionReasonTag = "ONNX_SIGNAL_BUY";
        }
        else if(signal == TRADE_SIGNAL_SELL)
        {
            m_sellVotes++;
            m_lastSignalTime = TimeCurrent();
            m_lastDecisionReasonTag = "ONNX_SIGNAL_SELL";
        }
        else
        {
            m_noneVotes++;
            m_lastDecisionReasonTag = "ONNX_NO_SIGNAL";
            confidence = 0.0;
            // Throttled diagnostic: log raw ONNX output once every 60 seconds
            datetime diagNow = TimeCurrent();
            if(m_lastNoSignalDiagTime == 0 || (diagNow - m_lastNoSignalDiagTime) >= 60)
            {
                PrintFormat("[AI-VOTE][ONNX] %s | onnxSignal=%d | confidence=%.3f | reason=%s | minConf=%.2f",
                            m_symbol, onnxSignal, confidence > 0.0 ? confidence : m_brain.GetConfidence(),
                            m_lastDecisionReasonTag, m_minConfidence);
                m_lastNoSignalDiagTime = diagNow;
            }
        }

        // Record prediction for direction calibration
        RecordDirectionPrediction(signal);

        LogVoteHeartbeat();
        return signal;
    }

    virtual string GetName(void) const override { return "ONNX AI"; }
    virtual ENUM_STRATEGY_TYPE GetType(void) const override { return STRATEGY_AI_ENHANCED; }
    virtual bool IsEnabled(void) const override { return m_enabled; }
    virtual void SetEnabled(const bool enabled) override { m_enabled = enabled; }
    virtual double GetWeight(void) const override { return GetCalibratedWeight(m_weight); }
    virtual void SetWeight(const double weight) override { m_weight = weight; }

    virtual bool IsDirectionDegenerate(void) const override
    {
        int windowSize = m_calibrationWindowSize;
        if(m_directionWindowCount < windowSize)
            return false;
        int buyCount = 0, sellCount = 0;
        int limit = MathMin(windowSize, 20); // Array is fixed at 20
        for(int i = 0; i < limit; i++)
        {
            if(m_directionWindow[i] == 1) buyCount++;
            else if(m_directionWindow[i] == -1) sellCount++;
        }
        int directionalCount = buyCount + sellCount;
        if(directionalCount < m_minDirectionalCount) return false;  // Not enough directional data
        double buyRatio = (double)buyCount / (double)directionalCount;
        double sellRatio = (double)sellCount / (double)directionalCount;
        return (buyRatio > m_calibrationRatioThreshold || sellRatio > m_calibrationRatioThreshold);
    }

    double GetDirectionalBias(void) const
    {
        int windowSize = m_calibrationWindowSize;
        if(m_directionWindowCount < windowSize) return 0.0;
        int buyCount = 0, sellCount = 0;
        int limit = MathMin(windowSize, 20); // Array is fixed at 20
        for(int i = 0; i < limit; i++)
        {
            if(m_directionWindow[i] == 1) buyCount++;
            else if(m_directionWindow[i] == -1) sellCount++;
        }
        int directionalCount = buyCount + sellCount;
        if(directionalCount < m_minDirectionalCount) return 0.0;
        return (double)buyCount / (double)directionalCount;
    }

    virtual double GetCalibratedWeight(double baseWeight) const override
    {
        if(!IsDirectionDegenerate())
            return baseWeight;
        double bias = GetDirectionalBias();
        if(bias > 0.95 || bias < 0.05)
            return baseWeight * 0.10;  // Extreme bias: 90% penalty
        if(bias > 0.90 || bias < 0.10)
            return baseWeight * 0.25;  // Severe bias: 75% penalty
        if(bias > 0.80 || bias < 0.20)
            return baseWeight * 0.50;  // Moderate bias: 50% penalty
        return baseWeight * 0.70;      // Mild bias: 30% penalty
    }
    virtual bool ValidateParameters(void) override { return m_featurePipeline != NULL && m_featurePipeline.IsReady() && m_brain.IsLoaded(); }

        virtual bool ValidateRiskManagerInjection(void) const override
        {
            return true; // MT5-native AI adapter: risk gate enforced at execution (CTradeManager pre-trade)
        }

        virtual bool ShouldBypassTierConfidenceFloor(void) const override
        {
            return false; // Default: no bypass
        }

        virtual datetime GetLastSignalTime(void) const override { return m_lastSignalTime; }
    virtual string GetLastDecisionReasonTag(void) const override { return m_lastDecisionReasonTag; }
    virtual void SetConfidenceThreshold(double threshold) override { m_minConfidence = threshold; }

    // Configurable direction calibration setters
    virtual void SetCalibrationWindowSize(int size) { m_calibrationWindowSize = MathMax(5, MathMin(size, 20)); }
    virtual void SetCalibrationRatioThreshold(double threshold) { m_calibrationRatioThreshold = MathMax(0.5, MathMin(threshold, 0.95)); }
    virtual void SetMinDirectionalCount(int count) { m_minDirectionalCount = MathMax(1, MathMin(count, 20)); }

    virtual void GetStatistics(int &signals, int &successful, double &accuracy) override
    {
        signals = (int)m_voteCount;
        successful = m_brain.GetActiveWins();
        accuracy = m_brain.GetActiveAccuracy();
    }

    virtual void OnNewBar(const string symbol, const ENUM_TIMEFRAMES timeframe) override
    {
    }

    virtual void OnTick(void) override
    {
    }

    virtual void OnTimer(void) override
    {
    }

    virtual double GetUncertainty(void) override
    {
        return 1.0 - m_brain.GetConfidence();
    }

    virtual bool IsStrategyHealthy(void) const override
    {
        return m_enabled && IsModelHealthy();
    }

    virtual bool IsModelHealthy(void) const override
    {
        return m_featurePipeline != NULL && m_featurePipeline.IsReady() && m_brain.IsLoaded();
    }

    virtual bool IsTraining(void) const override
    {
        return false;
    }

    virtual int GetTrainingSteps(void) const override
    {
        return m_brain.IsLoaded() ? 1 : 0;
    }

    virtual double GetTemperature(void) const override
    {
        return m_brain.GetTemperature();
    }

    virtual void SetTemperature(const double temperature) override
    {
        m_brain.SetTemperature(temperature);
    }

    virtual int GetCurrentRegime(void) const override
    {
        return 0;
    }

    virtual bool SaveCheckpoint(void) override
    {
        return false;
    }

    virtual string GetLastLoadStatus(void) const override
    {
        return m_brain.IsLoaded() ? "LOADED" : "NOT_LOADED";
    }

    // IUncertaintyEstimation
    virtual void GetConfidenceInterval(double &lower, double &upper) const override
    {
        double unc = 1.0 - m_brain.GetConfidence();
        double conf = 1.0 - unc;
        lower = MathMax(0.0, conf - unc);
        upper = MathMin(1.0, conf + unc);
    }

    virtual void EnableOnlineTraining(const bool enable) override
    {
        // ONNX models don't support online training
    }

    virtual bool TrainStep(void) override
    {
        return false; // Not supported for ONNX
    }

    virtual string GetTrainingState(void) const override
    {
        return "NOT_SUPPORTED";
    }

    virtual void OnRegimeChange(const int newRegime) override
    {
        // ONNX doesn't have regime awareness
    }

    virtual double GetHealthScore(void) const override
    {
        return IsModelHealthy() ? 1.0 : 0.0;
    }
};

#endif // CORE_STRATEGY_ONNX_AI_STRATEGY_ADAPTER_MQH
