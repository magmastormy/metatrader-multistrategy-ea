// Institutional Volatility Breakout Strategy
// Bollinger Band Squeeze + Volume Surge + ATR Stops
// Copyright 2026, Multi-Strategy EA
#ifndef VOLATILITY_BREAKOUT_STRATEGY_MQH
#define VOLATILITY_BREAKOUT_STRATEGY_MQH

#include "../Core/Strategy/StrategyBase.mqh"
#include "../Utilities/SafeCopyBuffer.mqh"
// Risk Manager for AGENTS.md invariant #1
#include "../Core/Risk/UnifiedRiskManager.mqh"
#include "../Core/Utils/SignalGuards.mqh"

enum ENUM_VB_ENTRY_TYPE
{
    VB_ENTRY_NONE = 0,
    VB_ENTRY_SQUEEZE_BREAKOUT,
    VB_ENTRY_ATR_EXPANSION,
    VB_ENTRY_COMBINED_SIGNAL,       // Squeeze + ATR + Volume: highest confidence tier
    VB_ENTRY_DOUBLE_SQUEEZE,       // BB + KC double squeeze (TTM Squeeze)
    VB_ENTRY_RETEST,               // Breakout + retest confirmation
    VB_ENTRY_FAILURE_REVERSAL      // Breakout failure reversal
};

struct SVolatilityBreakoutSignal
{
    ENUM_VB_ENTRY_TYPE entryType;
    ENUM_TRADE_SIGNAL direction;
    double entryPrice;
    double stopLoss;
    double takeProfit;
    double confidence;
    string reason;

    SVolatilityBreakoutSignal() :
        entryType(VB_ENTRY_NONE),
        direction(TRADE_SIGNAL_NONE),
        entryPrice(0),
        stopLoss(0),
        takeProfit(0),
        confidence(0),
        reason("") {}
};

class CVolatilityBreakoutStrategy : public CStrategyBase
{
private:
    int m_bbHandle;           // squeeze detection
    int m_atrHandle;
    int m_volumeHandle;

    int m_bbPeriod;
    double m_bbDeviation;     // in standard deviations
    int m_atrPeriod;
    double m_squeezeThreshold;// BB width percentile (0.20 = 20th percentile)
    double m_volumeMultiplier;// multiple of the average volume
    double m_atrExpansionMult;
    int m_lookbackPeriods;    // squeeze lookback, in bars
    double m_atrStopMult;      // stop distance, in ATRs
    double m_atrTargetMult;    // target distance, in ATRs (3.0 vs 1.5 stop = 2.0R)

    // AGENTS.md invariant #1: every trade is gated by this
    CUnifiedRiskManager* m_riskManager;

    datetime m_lastSignalBar;
    datetime m_lastDeferLog;      // throttles the not-ready notice
    int m_signalsGenerated;
    bool m_inSqueeze;
    int     m_kcEmaHandle;        // Keltner Channel EMA midline
    int     m_adxHandle;          // ADX rising filter
    double  m_squeezeHighPrice;   // Price level when squeeze detected (for retest)
    double  m_squeezeLowPrice;    // Price level when squeeze detected (for retest)
    int     m_squeezeBar;         // Bar index when squeeze was detected
    bool    m_breakoutFailed;
    ENUM_TRADE_SIGNAL m_breakoutFailedDirection; // Direction of the failed breakout

    // One notice per minute per instance: at a bar close every symbol asks at the same instant,
    // so an unthrottled line here would be 13 lines per bar for a condition that lasts milliseconds.
    void NoticeDeferredRead(const string what)
    {
        if(TimeCurrent() - m_lastDeferLog < 60)
            return;
        m_lastDeferLog = TimeCurrent();
        PrintFormat("[VOLBREAK-DEFER] %s not ready at bar close - retrying next cycle | Symbol=%s TF=%s",
                    what, m_symbol, EnumToString(m_timeframe));
    }

public:
    CVolatilityBreakoutStrategy(const string name = "Volatility Breakout v2.0", int magic = 0) :
        CStrategyBase(name, magic),
        m_bbHandle(INVALID_HANDLE),
        m_atrHandle(INVALID_HANDLE),
        m_volumeHandle(INVALID_HANDLE),
        m_bbPeriod(20),
        m_bbDeviation(2.0),
        m_atrPeriod(14),
        m_squeezeThreshold(0.20),
        m_volumeMultiplier(1.5),
        m_atrExpansionMult(1.3),
        m_lookbackPeriods(10),
        m_atrStopMult(1.5),
        m_atrTargetMult(3.0),
        m_riskManager(NULL),
        m_lastSignalBar(0),
        m_lastDeferLog(0),
        m_signalsGenerated(0),
        m_inSqueeze(false),
        m_kcEmaHandle(INVALID_HANDLE),
        m_adxHandle(INVALID_HANDLE),
        m_squeezeHighPrice(0),
        m_squeezeLowPrice(0),
        m_squeezeBar(0),
        m_breakoutFailed(false),
        m_breakoutFailedDirection(TRADE_SIGNAL_NONE)
    {
        m_strategyPrefix = "VOLBREAK";
        m_minConfidence = 0.65; // Higher threshold for breakout trades
    }

    ~CVolatilityBreakoutStrategy()
    {
        Cleanup();
    }

    void Cleanup()
    {
        // CIndicatorManager owns these handles - never IndicatorRelease them here
        m_bbHandle = INVALID_HANDLE;
        m_atrHandle = INVALID_HANDLE;
        m_volumeHandle = INVALID_HANDLE;
        m_kcEmaHandle = INVALID_HANDLE;
        m_adxHandle = INVALID_HANDLE;
        // Risk manager is not owned by this strategy - do NOT delete
        m_riskManager = NULL;
    }

    virtual bool Init(const string symbol, const ENUM_TIMEFRAMES timeframe, void* tradeMgr, void* posSizer, void* unifiedRiskMgr = NULL) override
    {
        if(!CStrategyBase::Init(symbol, timeframe, tradeMgr, posSizer, unifiedRiskMgr))
            return false;

        m_bbHandle = CIndicatorManager::Instance().GetBandsHandle(symbol, timeframe, m_bbPeriod, 0, m_bbDeviation, PRICE_CLOSE);
        m_atrHandle = CIndicatorManager::Instance().GetATRHandle(symbol, timeframe, m_atrPeriod);
        m_volumeHandle = CIndicatorManager::Instance().GetVolumesHandle(symbol, timeframe, VOLUME_TICK);

        // Keltner Channel midline (EMA 20) and ADX(14)
        m_kcEmaHandle = CIndicatorManager::Instance().GetMAHandle(m_symbol, m_timeframe, 20, 0, MODE_EMA, PRICE_CLOSE);
        m_adxHandle = CIndicatorManager::Instance().GetADXHandle(m_symbol, m_timeframe, 14);

        if(m_bbHandle == INVALID_HANDLE || m_atrHandle == INVALID_HANDLE || m_volumeHandle == INVALID_HANDLE)
        {
            Print("[VOLBREAK] Failed to create indicator handles");
            return false;
        }

        // Injected through Init(); without it every trade would bypass risk validation
        m_riskManager = GetUnifiedRiskManager();
        if(m_riskManager == NULL)
            Print("[VOLBREAK] WARNING: UnifiedRiskManager not provided - every setup will be rejected.");

        PrintFormat("[VOLBREAK] Initialized | BB(%d,%.1f) | ATR(%d) | Squeeze=%.0f%% | Vol=%.1fx | ATR_Exp=%.1fx",
                   m_bbPeriod, m_bbDeviation, m_atrPeriod,
                   m_squeezeThreshold * 100, m_volumeMultiplier, m_atrExpansionMult);

        return true;
    }

    virtual void Deinit() override
    {
        Cleanup();
        CStrategyBase::Deinit();
    }

    virtual void OnNewBar(const string symbol, const ENUM_TIMEFRAMES timeframe) override
    {
        if(!IsEnabled() || !m_is_initialized)
            return;
        if(symbol != m_symbol || timeframe != m_timeframe)
            return;

        int currentBar = iBars(m_symbol, m_timeframe);
        if(currentBar == m_lastSignalBar)
            return;
        m_lastSignalBar = currentBar;
    }

    virtual ENUM_TRADE_SIGNAL GetSignal(double &confidence) override
    {
        confidence = 0.0;
        SetDecisionReasonTag("VOLBREAK_UNSET");

        if(!IsEnabled() || !m_is_initialized)
            return RejectSignal("VOLBREAK_DISABLED_OR_UNINIT");

        double bbUpper[2], bbMiddle[2], bbLower[2];
        if(!SafeCopyBuffer(m_bbHandle, 1, 1, 2, bbUpper) ||  // Upper band
           !SafeCopyBuffer(m_bbHandle, 0, 1, 2, bbMiddle) || // Middle band
           !SafeCopyBuffer(m_bbHandle, 2, 1, 2, bbLower))    // Lower band
        {
            // A bar rollover leaves every indicator one recalculation behind for a few hundred
            // milliseconds, and all thirteen symbols ask at the same instant. Recomputing the
            // bands from raw rates here is what turned a bar close into a 1.0-3.3 s scan (every
            // slow [SCAN-COST] maxUs reading in the 2026-11-12 journal lands on one), and the ATR
            // branch flat-filled all twelve slots, which pinned the expansion ratio at 1.0 and
            // blinded the gate this row exists for. Wait for the engine: the next scan is
            // milliseconds away and the cooldown latch is only set on a real evaluation.
            NoticeDeferredRead("BB buffer");
            return RejectSignal("VOLBREAK_DATA_NOT_READY");
        }

        double atrBuffer[12];  // Current + lookback for comparison
        if(!SafeCopyBuffer(m_atrHandle, 0, 1, 12, atrBuffer))
        {
            NoticeDeferredRead("ATR buffer");
            return RejectSignal("VOLBREAK_DATA_NOT_READY");
        }

        // Volume is confirmation-only: a copy failure leaves volRatio at its neutral 1.0
        double volumeBuffer[11];
        bool volumeAvailable = SafeCopyBuffer(m_volumeHandle, 0, 1, 11, volumeBuffer);

        double currentPrice = iClose(m_symbol, m_timeframe, 1);
        double prevPrice = iClose(m_symbol, m_timeframe, 2);

        // Static arrays are NOT as-series: [0] is the OLDEST of the copied window, so with
        // count=11, start=1 the newest bar (shift 1) is index 10.
        double volRatio = 1.0;
        if(volumeAvailable)
        {
            double currentVol = volumeBuffer[10];
            double avgVol = 0;
            for(int i = 0; i < 10; i++)
                avgVol += volumeBuffer[i];
            avgVol /= 10.0;
            volRatio = (avgVol > 0) ? (currentVol / avgVol) : 1.0;
        }

        // Same ordering rule: the newest ATR is index 11
        double curATR = atrBuffer[11];
        double avgATR = 0;
        for(int i = 1; i < 11; i++)
            avgATR += atrBuffer[i];
        avgATR /= 10.0;

        double atrRatio = (avgATR > 0) ? (curATR / avgATR) : 1.0;

        // BB width drives squeeze detection; bb buffers: count=2, start=1 -> [0]=shift 2 (pre-breakout), [1]=shift 1 (newest closed)
        double bbWidth = bbUpper[1] - bbLower[1];
        double bbWidthPercent = (bbMiddle[1] > 0) ? (bbWidth / bbMiddle[1]) : 0;
        double prevBbWidth = bbUpper[0] - bbLower[0];
        double prevBbWidthPercent = (bbMiddle[0] > 0) ? (prevBbWidth / bbMiddle[0]) : 0;

        // A breakout candle expands BB width on bar 1, so check squeeze on either bar 1 or pre-breakout bar 2
        bool isInSqueeze = DetectSqueezeState(bbWidthPercent) || DetectSqueezeState(prevBbWidthPercent);

        // Pass the newest closed-bar bands ([1]). Under SafeCopyBuffer's oldest-first
        // layout [0] is shift 2, which would test the breach against two-bars-old levels
        // and miss real breakouts.
        SVolatilityBreakoutSignal signal = DetectBreakoutSignal(
            currentPrice, prevPrice,
            bbUpper[1], bbMiddle[1], bbLower[1],
            curATR, atrRatio,
            volRatio,
            isInSqueeze
        );

        if(signal.direction == TRADE_SIGNAL_NONE)
            return RejectSignal("VOLBREAK_NO_SIGNAL");

        if(signal.confidence < m_minConfidence)
        {
            PrintFormat("[VOLBREAK] Low confidence | %.1f%% < %.1f%%",
                       signal.confidence * 100, m_minConfidence * 100);
            return RejectSignal("VOLBREAK_LOW_CONFIDENCE");
        }

        // Plain breakouts need ADX rising or active trend (>= 18); squeeze/failure reversals are exempt from rising lag
        if(signal.entryType != VB_ENTRY_FAILURE_REVERSAL &&
           signal.entryType != VB_ENTRY_DOUBLE_SQUEEZE &&
           !ADXRising())
        {
            return RejectSignal("VOLBREAK_ADX_NOT_RISING");
        }

        // Local pre-trade guard before the risk gate: a zero-distance ATR stop (flat ATR), a
        // target that does not cover the stop, or a spread wider than half the stop is refused here.
        double guardPoint = SymbolInfoDouble(m_symbol, SYMBOL_POINT);
        long guardSpreadPoints = SymbolInfoInteger(m_symbol, SYMBOL_SPREAD);
        double guardSpread = (guardPoint > 0) ? (double)guardSpreadPoints * guardPoint : 0.0;
        // Measure from the live fill side; the closed-bar entry reference can be stale.
        signal.entryPrice = (signal.direction == TRADE_SIGNAL_BUY) ? SymbolInfoDouble(m_symbol, SYMBOL_ASK)
                                                                   : SymbolInfoDouble(m_symbol, SYMBOL_BID);
        if(signal.entryPrice <= 0.0)
            return RejectSignal("VOLBREAK_NO_PRICE");
        if(!CSignalGuards::IsSignalTradable(signal.entryPrice, signal.stopLoss, signal.takeProfit, guardSpread))
            return RejectSignal("VOLBREAK_NOT_TRADABLE");

        STradeValidationRequest request;
        request.symbol = m_symbol;
        request.orderType = (signal.direction == TRADE_SIGNAL_BUY) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
        request.lotSize = SymbolInfoDouble(m_symbol, SYMBOL_VOLUME_MIN);
        request.stopLossPips = (signal.stopLoss > 0) ? MathAbs(signal.entryPrice - signal.stopLoss) / SymbolInfoDouble(m_symbol, SYMBOL_POINT) : 0;
        request.takeProfitPips = (signal.takeProfit > 0) ? MathAbs(signal.takeProfit - signal.entryPrice) / SymbolInfoDouble(m_symbol, SYMBOL_POINT) : 0;
        request.confidence = signal.confidence;
        request.strategy = GetName();
        request.clusterCode = "";

        SetProposedStops(request.stopLossPips, request.takeProfitPips);
        // Publish the real confidence before gating: it was written after the risk call, so the
        // gate and its log saw whatever the out-parameter held on entry (0.0 on a fresh call).
        confidence = signal.confidence;
        if(!ValidateWithRiskManager(request, "VOLBREAK", confidence))
            return TRADE_SIGNAL_NONE;

        m_lastSignalBar = iBars(m_symbol, m_timeframe);
        m_inSqueeze = isInSqueeze;
        m_signalsGenerated++;
        RecordSignal();
        SetDecisionReasonTag(signal.direction == TRADE_SIGNAL_BUY ? "VOLBREAK_SIGNAL_BUY" : "VOLBREAK_SIGNAL_SELL");

        // [CONSENSUS-DIAG] log required by AGENTS.md §6
        LogConsensusDiag(signal.direction, StringFormat("Type: %s | BB_Width=%.4f%% | ATR_Ratio=%.2f | Vol=%.2fx | Squeeze=%s", EnumToString(signal.entryType), bbWidthPercent * 100, atrRatio, volRatio, isInSqueeze ? "YES" : "NO"), confidence);

        PrintFormat("[VOLBREAK] %s: %s | Entry: %.5f | SL: %.5f | TP: %.5f | Conf: %.1f%% | %s",
                   m_symbol,
                   signal.direction == TRADE_SIGNAL_BUY ? "BUY" : "SELL",
                   signal.entryPrice,
                   signal.stopLoss,
                   signal.takeProfit,
                   confidence * 100,
                   signal.reason);

        return signal.direction;
    }

    virtual ENUM_STRATEGY_TYPE GetType() const override { return STRATEGY_VOLATILITY_BREAKOUT; }

private:
    bool DetectSqueezeState(double currentBBWidthPercent)
    {
        double bbUpperHist[], bbLowerHist[], bbMiddleHist[];
        int historySize = m_lookbackPeriods + 2;

        if(!SafeCopyBuffer(m_bbHandle, 1, 1, historySize, bbUpperHist) ||
           !SafeCopyBuffer(m_bbHandle, 2, 1, historySize, bbLowerHist) ||
           !SafeCopyBuffer(m_bbHandle, 0, 1, historySize, bbMiddleHist))
        {
            return false; // squeeze history unavailable
        }

        double widths[];
        ArrayResize(widths, m_lookbackPeriods);

        for(int i = 0; i < m_lookbackPeriods; i++)
        {
            double width = bbUpperHist[i] - bbLowerHist[i];
            double widthPct = (bbMiddleHist[i] > 0) ? (width / bbMiddleHist[i]) : 0;
            widths[i] = widthPct;
        }

        ArraySort(widths);

        // Squeeze line = m_squeezeThreshold percentile of the window's BB widths
        int percentileIndex = (int)(m_lookbackPeriods * m_squeezeThreshold);
        percentileIndex = MathMax(0, MathMin(percentileIndex, m_lookbackPeriods - 1));
        double squeezeThreshold = widths[percentileIndex];

        // Width at or below that percentile counts as a squeeze
        bool inSqueeze = (currentBBWidthPercent <= squeezeThreshold);

        if(inSqueeze && !m_inSqueeze)
        {
            PrintFormat("[VOLBREAK-SQUEEZE] Squeeze detected | Width=%.4f%% <= Threshold=%.4f%%",
                       currentBBWidthPercent * 100, squeezeThreshold * 100);
        }

        return inSqueeze;
    }

    SVolatilityBreakoutSignal DetectBreakoutSignal(
        double price, double prevPrice,
        double bbUpper, double bbMiddle, double bbLower,
        double curATR, double atrRatio,
        double volRatio,
        bool isInSqueeze)
    {
        SVolatilityBreakoutSignal signal;

        // Failure reversal is evaluated first: it overrides a fresh breakout
        ENUM_TRADE_SIGNAL failureDirection;
        if(DetectBreakoutFailure(failureDirection))
        {
            signal.entryType = VB_ENTRY_FAILURE_REVERSAL;
            signal.direction = failureDirection;
            signal.entryPrice = price;
            signal.stopLoss = (failureDirection == TRADE_SIGNAL_BUY) ? (price - m_atrStopMult * curATR) : (price + m_atrStopMult * curATR);
            signal.takeProfit = (failureDirection == TRADE_SIGNAL_BUY) ? (price + m_atrTargetMult * curATR) : (price - m_atrTargetMult * curATR);
            signal.confidence = 0.70;
            signal.reason = "Breakout failure reversal";
            PrintFormat("[VOL-BREAKOUT] Breakout failure reversal | Direction=%s",
                       failureDirection == TRADE_SIGNAL_BUY ? "BUY" : "SELL");
            return signal;
        }

        // Retest entry is evaluated before fresh breakouts.
        // The direction used to be inferred from where price sat relative to the squeeze high, which
        // handed BreakoutWithRetest the SELL test whenever price was still inside the old range - so a
        // valid long retest could never be seen. Ask for each direction and take the one that qualifies.
        ENUM_TRADE_SIGNAL retestDirection = TRADE_SIGNAL_NONE;
        if(BreakoutWithRetest(TRADE_SIGNAL_BUY))
            retestDirection = TRADE_SIGNAL_BUY;
        else if(BreakoutWithRetest(TRADE_SIGNAL_SELL))
            retestDirection = TRADE_SIGNAL_SELL;

        if(retestDirection != TRADE_SIGNAL_NONE)
        {
            signal.entryType = VB_ENTRY_RETEST;
            signal.direction = retestDirection;
            signal.entryPrice = price;
            signal.stopLoss = (retestDirection == TRADE_SIGNAL_BUY) ? (price - m_atrStopMult * curATR) : (price + m_atrStopMult * curATR);
            signal.takeProfit = (retestDirection == TRADE_SIGNAL_BUY) ? (price + m_atrTargetMult * curATR) : (price - m_atrTargetMult * curATR);
            signal.confidence = 0.78;
            signal.reason = "Breakout + retest confirmation";
            PrintFormat("[VOL-BREAKOUT] Retest entry | Direction=%s",
                       retestDirection == TRADE_SIGNAL_BUY ? "BUY" : "SELL");
            return signal;
        }

        // Breakout confirmation: this closed bar breaches the band, the previous one did not
        bool brokeAboveBB = (price > bbUpper && prevPrice <= bbUpper);
        bool atrExpanding = (atrRatio >= m_atrExpansionMult);
        bool volumeSurge = (volRatio >= m_volumeMultiplier);

        if(brokeAboveBB)
        {
            // Double Squeeze (BB inside KC): highest confidence tier
            if(DoubleSqueeze() && isInSqueeze)
            {
                signal.entryType = VB_ENTRY_DOUBLE_SQUEEZE;
                signal.direction = TRADE_SIGNAL_BUY;
                signal.entryPrice = price;
                signal.stopLoss = (signal.direction == TRADE_SIGNAL_BUY) ? (price - m_atrStopMult * curATR) : (price + m_atrStopMult * curATR);
                signal.takeProfit = price + m_atrTargetMult * curATR;
                signal.confidence = 0.85;
                signal.reason = "BB+KC Double Squeeze (TTM Squeeze)";

                // Store squeeze levels for retest/failure detection
                m_squeezeHighPrice = iHigh(m_symbol, m_timeframe, 1);
                m_squeezeLowPrice = iLow(m_symbol, m_timeframe, 1);
                m_squeezeBar = iBars(m_symbol, m_timeframe);

                PrintFormat("[VOL-BREAKOUT] Double Squeeze detected | BB inside KC | Conf=%.2f", signal.confidence);
                return signal;
            }
            else if(isInSqueeze && atrExpanding && volumeSurge)
            {
                signal.entryType = VB_ENTRY_COMBINED_SIGNAL;
                signal.direction = TRADE_SIGNAL_BUY;
                signal.entryPrice = price;
                signal.stopLoss = (signal.direction == TRADE_SIGNAL_BUY) ? (price - m_atrStopMult * curATR) : (price + m_atrStopMult * curATR);
                signal.takeProfit = price + m_atrTargetMult * curATR;
                signal.confidence = 0.80 + (volRatio - 1.0) * 0.05;
                signal.confidence = MathMin(1.0, signal.confidence);
                signal.reason = "Combined: Squeeze breakout + ATR expansion + Volume surge";

                PrintFormat("[VOLBREAK-SIGNAL] BUY combined signal | Price=%.5f > BB_Upper=%.5f | ATR_Ratio=%.2f | Vol=%.2fx",
                           price, bbUpper, atrRatio, volRatio);

                return signal;
            }

            if(isInSqueeze || atrExpanding)
            {
                signal.entryType = VB_ENTRY_SQUEEZE_BREAKOUT;
                signal.direction = TRADE_SIGNAL_BUY;
                signal.entryPrice = price;
                signal.stopLoss = (signal.direction == TRADE_SIGNAL_BUY) ? (price - m_atrStopMult * curATR) : (price + m_atrStopMult * curATR);
                signal.takeProfit = price + m_atrTargetMult * curATR;
                signal.confidence = 0.70 + (volRatio - 1.0) * 0.05;
                signal.confidence = MathMin(1.0, signal.confidence);
                signal.reason = isInSqueeze ? "Squeeze breakout" : "ATR expansion breakout";

                return signal;
            }

            // Plain band breakout: only valid with a volume surge
            if(volumeSurge)
            {
                signal.entryType = VB_ENTRY_ATR_EXPANSION;
                signal.direction = TRADE_SIGNAL_BUY;
                signal.entryPrice = price;
                signal.stopLoss = (signal.direction == TRADE_SIGNAL_BUY) ? (price - m_atrStopMult * curATR) : (price + m_atrStopMult * curATR);
                signal.takeProfit = price + m_atrTargetMult * curATR;
                signal.confidence = 0.65;
                signal.reason = "BB breakout with volume";

                return signal;
            }
        }

        bool brokeBelowBB = (price < bbLower && prevPrice >= bbLower);

        if(brokeBelowBB)
        {
            // Double Squeeze (BB inside KC): highest confidence tier
            if(DoubleSqueeze() && isInSqueeze)
            {
                signal.entryType = VB_ENTRY_DOUBLE_SQUEEZE;
                signal.direction = TRADE_SIGNAL_SELL;
                signal.entryPrice = price;
                signal.stopLoss = (signal.direction == TRADE_SIGNAL_BUY) ? (price - m_atrStopMult * curATR) : (price + m_atrStopMult * curATR);
                signal.takeProfit = price - m_atrTargetMult * curATR;
                signal.confidence = 0.85;
                signal.reason = "BB+KC Double Squeeze (TTM Squeeze)";

                // Store squeeze levels for retest/failure detection
                m_squeezeHighPrice = iHigh(m_symbol, m_timeframe, 1);
                m_squeezeLowPrice = iLow(m_symbol, m_timeframe, 1);
                m_squeezeBar = iBars(m_symbol, m_timeframe);

                PrintFormat("[VOL-BREAKOUT] Double Squeeze detected | BB inside KC | Conf=%.2f", signal.confidence);
                return signal;
            }
            else if(isInSqueeze && atrExpanding && volumeSurge)
            {
                signal.entryType = VB_ENTRY_COMBINED_SIGNAL;
                signal.direction = TRADE_SIGNAL_SELL;
                signal.entryPrice = price;
                signal.stopLoss = (signal.direction == TRADE_SIGNAL_BUY) ? (price - m_atrStopMult * curATR) : (price + m_atrStopMult * curATR);
                signal.takeProfit = price - m_atrTargetMult * curATR;
                signal.confidence = 0.80 + (volRatio - 1.0) * 0.05;
                signal.confidence = MathMin(1.0, signal.confidence);
                signal.reason = "Combined: Squeeze breakout + ATR expansion + Volume surge";

                PrintFormat("[VOLBREAK-SIGNAL] SELL combined signal | Price=%.5f < BB_Lower=%.5f | ATR_Ratio=%.2f | Vol=%.2fx",
                           price, bbLower, atrRatio, volRatio);

                return signal;
            }

            if(isInSqueeze || atrExpanding)
            {
                signal.entryType = VB_ENTRY_SQUEEZE_BREAKOUT;
                signal.direction = TRADE_SIGNAL_SELL;
                signal.entryPrice = price;
                signal.stopLoss = (signal.direction == TRADE_SIGNAL_BUY) ? (price - m_atrStopMult * curATR) : (price + m_atrStopMult * curATR);
                signal.takeProfit = price - m_atrTargetMult * curATR;
                signal.confidence = 0.70 + (volRatio - 1.0) * 0.05;
                signal.confidence = MathMin(1.0, signal.confidence);
                signal.reason = isInSqueeze ? "Squeeze breakout" : "ATR expansion breakout";

                return signal;
            }

            // Plain band breakout: only valid with a volume surge
            if(volumeSurge)
            {
                signal.entryType = VB_ENTRY_ATR_EXPANSION;
                signal.direction = TRADE_SIGNAL_SELL;
                signal.entryPrice = price;
                signal.stopLoss = (signal.direction == TRADE_SIGNAL_BUY) ? (price - m_atrStopMult * curATR) : (price + m_atrStopMult * curATR);
                signal.takeProfit = price - m_atrTargetMult * curATR;
                signal.confidence = 0.65;
                signal.reason = "BB breakout with volume";

                return signal;
            }
        }

        return signal;
    }

    // Double Squeeze: the whole BB sits inside the Keltner Channel (TTM Squeeze)
    bool DoubleSqueeze()
    {
        if(m_bbHandle == INVALID_HANDLE || m_kcEmaHandle == INVALID_HANDLE || m_atrHandle == INVALID_HANDLE)
            return false;

        double bbUpper[1], bbLower[1], kcEma[1], atr[1];
        if(!SafeCopyBuffer(m_bbHandle, 1, 1, 1, bbUpper) ||  // Upper band
           !SafeCopyBuffer(m_bbHandle, 2, 1, 1, bbLower) ||  // Lower band
           !SafeCopyBuffer(m_kcEmaHandle, 0, 1, 1, kcEma) ||
           !SafeCopyBuffer(m_atrHandle, 0, 1, 1, atr))
            return false;

        // Keltner Channel: EMA(20) +/- 2*ATR
        double kcUpper = kcEma[0] + 2.0 * atr[0];
        double kcLower = kcEma[0] - 2.0 * atr[0];

        return (bbUpper[0] < kcUpper && bbLower[0] > kcLower);
    }

    bool ADXRising()
    {
        // Fail closed: missing ADX is not "expanding volatility".
        if(m_adxHandle == INVALID_HANDLE)
            return false;

        double adx[2];
        if(!SafeCopyBuffer(m_adxHandle, 0, 1, 2, adx))
            return false;

        // SafeCopyBuffer lands oldest-first ([0]=shift 2, [1]=shift 1), so rising or active expansion (>= 18) passes.
        return (adx[1] > adx[0] || adx[1] >= 18.0);
    }

    // Retest confirmation: price broke the squeeze level and traded back to it
    bool BreakoutWithRetest(ENUM_TRADE_SIGNAL direction)
    {
        if(m_squeezeBar == 0) return false;

        int barsSinceSqueeze = iBars(m_symbol, m_timeframe) - m_squeezeBar;
        if(barsSinceSqueeze > 5 || barsSinceSqueeze < 1) return false;  // Must be 1-5 bars ago

        double close1 = iClose(m_symbol, m_timeframe, 1);
        double low1 = iLow(m_symbol, m_timeframe, 1);
        double high1 = iHigh(m_symbol, m_timeframe, 1);

        // The retest must reach the level zone, not just pass under it: without a lower
        // bound any bar that crashed far through the level counted, and the multiplicative
        // band was ~200 price units wide on BTC and sub-tick on some FX pairs.
        if(direction == TRADE_SIGNAL_BUY)
        {
            // Closed above the squeeze high with the low inside the +-0.2% retest band
            return (close1 > m_squeezeHighPrice &&
                    low1 <= m_squeezeHighPrice * 1.002 && low1 >= m_squeezeHighPrice * 0.998);
        }
        else
        {
            // Closed below the squeeze low with the high inside the +-0.2% retest band
            return (close1 < m_squeezeLowPrice &&
                    high1 >= m_squeezeLowPrice * 0.998 && high1 <= m_squeezeLowPrice * 1.002);
        }
    }

    // Failed breakout: the level broke but price closed back inside it
    bool DetectBreakoutFailure(ENUM_TRADE_SIGNAL &outDirection)
    {
        if(m_squeezeBar == 0) return false;

        int barsSinceSqueeze = iBars(m_symbol, m_timeframe) - m_squeezeBar;
        if(barsSinceSqueeze > 5 || barsSinceSqueeze < 2) return false;

        double close1 = iClose(m_symbol, m_timeframe, 1);
        double high1 = iHigh(m_symbol, m_timeframe, 1);
        double low1 = iLow(m_symbol, m_timeframe, 1);

        // Broke up, then closed back inside = bearish reversal
        if(high1 > m_squeezeHighPrice && close1 < m_squeezeHighPrice)
        {
            outDirection = TRADE_SIGNAL_SELL;
            m_breakoutFailed = true;
            m_breakoutFailedDirection = TRADE_SIGNAL_SELL;
            return true;
        }

        // Broke down, then closed back inside = bullish reversal
        if(low1 < m_squeezeLowPrice && close1 > m_squeezeLowPrice)
        {
            outDirection = TRADE_SIGNAL_BUY;
            m_breakoutFailed = true;
            m_breakoutFailedDirection = TRADE_SIGNAL_BUY;
            return true;
        }

        return false;
    }
};

#endif

