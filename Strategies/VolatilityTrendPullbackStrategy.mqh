// Volatility Trend Pullback Strategy
// Regime-filtered trend-continuation pullback into the EMA(21) value zone,
// confirmed by momentum reclaim and volatility-bounded structural 2R stops.
#ifndef VOLATILITY_TREND_PULLBACK_STRATEGY_MQH
#define VOLATILITY_TREND_PULLBACK_STRATEGY_MQH

#include "../Core/Strategy/StrategyBase.mqh"
#include "../Core/Utils/SignalGuards.mqh"
#include "../Utilities/SafeCopyBuffer.mqh"

class CVolatilityTrendPullbackStrategy : public CStrategyBase
{
private:
    int      m_fastEmaPeriod;      // 21 - dynamic value zone
    int      m_slowEmaPeriod;      // 55 - trend anchor
    int      m_atrPeriod;          // 14
    int      m_adxPeriod;          // 14
    int      m_rsiPeriod;          // 14
    double   m_minAdx;             // 16.0 - minimum trend presence
    double   m_minSlAtr;           // 1.0 ATR floor
    double   m_maxSlAtr;           // 2.2 ATR ceiling
    double   m_rewardMultiple;     // 2.0R target

    int      m_fastEmaHandle;
    int      m_slowEmaHandle;
    int      m_atrHandle;
    int      m_adxHandle;
    int      m_rsiHandle;

    datetime m_lastSignalBar;

    double PointSize() const
    {
        double point = SymbolInfoDouble(m_symbol, SYMBOL_POINT);
        return (point > 0.0 ? point : 0.0);
    }

protected:
    virtual void HandleNewBar() override { RefreshForNewBar(); }

public:
    CVolatilityTrendPullbackStrategy(const string name = "Volatility Trend Pullback") :
        CStrategyBase(name, 0),
        m_fastEmaPeriod(21),
        m_slowEmaPeriod(55),
        m_atrPeriod(14),
        m_adxPeriod(14),
        m_rsiPeriod(14),
        m_minAdx(16.0),
        m_minSlAtr(1.0),
        m_maxSlAtr(2.2),
        m_rewardMultiple(2.0),
        m_fastEmaHandle(INVALID_HANDLE),
        m_slowEmaHandle(INVALID_HANDLE),
        m_atrHandle(INVALID_HANDLE),
        m_adxHandle(INVALID_HANDLE),
        m_rsiHandle(INVALID_HANDLE),
        m_lastSignalBar(0)
    {
        m_strategyPrefix = "VTPB";
        OverrideMinConfidence(0.58);
    }

    virtual ~CVolatilityTrendPullbackStrategy()
    {
        Deinit();
    }

    virtual bool Init(const string symbol, const ENUM_TIMEFRAMES timeframe,
                      void* tradeMgr, void* posSizer, void* unifiedRiskMgr = NULL) override
    {
        if(!CStrategyBase::Init(symbol, timeframe, tradeMgr, posSizer, unifiedRiskMgr))
            return false;

        CIndicatorManager* ind = CIndicatorManager::Instance();
        if(ind == NULL)
            return false;

        m_fastEmaHandle = ind.GetMAHandle(symbol, timeframe, m_fastEmaPeriod, 0, MODE_EMA, PRICE_CLOSE);
        m_slowEmaHandle = ind.GetMAHandle(symbol, timeframe, m_slowEmaPeriod, 0, MODE_EMA, PRICE_CLOSE);
        m_atrHandle     = ind.GetATRHandle(symbol, timeframe, m_atrPeriod);
        m_adxHandle     = ind.GetADXHandle(symbol, timeframe, m_adxPeriod);
        m_rsiHandle     = ind.GetRSIHandle(symbol, timeframe, m_rsiPeriod, PRICE_CLOSE);

        if(m_fastEmaHandle == INVALID_HANDLE || m_slowEmaHandle == INVALID_HANDLE ||
           m_atrHandle == INVALID_HANDLE || m_adxHandle == INVALID_HANDLE ||
           m_rsiHandle == INVALID_HANDLE)
        {
            PrintFormat("[VTPB] Init failed | %s %s | ema=%d/%d atr=%d adx=%d rsi=%d",
                        symbol, EnumToString(timeframe), m_fastEmaHandle, m_slowEmaHandle,
                        m_atrHandle, m_adxHandle, m_rsiHandle);
            return false;
        }

        if(GetUnifiedRiskManager() == NULL)
            Print("[VTPB] WARNING: UnifiedRiskManager not provided - every setup will be rejected.");

        return true;
    }

    virtual void Deinit() override
    {
        // Shared handles belong to CIndicatorManager; invalidate only.
        m_fastEmaHandle = INVALID_HANDLE;
        m_slowEmaHandle = INVALID_HANDLE;
        m_atrHandle     = INVALID_HANDLE;
        m_adxHandle     = INVALID_HANDLE;
        m_rsiHandle     = INVALID_HANDLE;
        CStrategyBase::Deinit();
    }

    virtual void OnTick() override
    {
        // Closed-bar evaluation only; consensus polls GetSignal().
    }

    virtual ENUM_STRATEGY_TYPE GetType() const override { return (ENUM_STRATEGY_TYPE)STRATEGY_SUPPORT_RESISTANCE; }
    virtual string GetName() const override { return "Volatility Trend Pullback"; }

    virtual ENUM_TRADE_SIGNAL ExecuteSignal(double &confidence) override
    {
        confidence = 0.0;
        SetDecisionReasonTag("VTPB_UNSET");

        if(!m_is_initialized)
            return RejectSignal("VTPB_UNINITIALIZED");

        if(m_fastEmaHandle == INVALID_HANDLE || m_slowEmaHandle == INVALID_HANDLE ||
           m_atrHandle == INVALID_HANDLE || m_adxHandle == INVALID_HANDLE ||
           m_rsiHandle == INVALID_HANDLE)
            return RejectSignal("VTPB_INVALID_HANDLES");

        datetime barTime = iTime(m_symbol, m_timeframe, 1);
        if(barTime <= 0)
            return RejectSignal("VTPB_NO_BAR_TIME");
        if(barTime == m_lastSignalBar)
            return RejectSignal("VTPB_SAME_BAR");

        // Oldest-first static buffer copies on closed bars (shift 1..)
        double fastEma[2], slowEma[6], atr[1], adx[1], rsi[1];
        if(!SafeCopyBuffer(m_fastEmaHandle, 0, 1, 2, fastEma) ||
           !SafeCopyBuffer(m_slowEmaHandle, 0, 1, 6, slowEma) ||
           !SafeCopyBuffer(m_atrHandle, 0, 1, 1, atr) ||
           !SafeCopyBuffer(m_adxHandle, 0, 1, 1, adx) ||
           !SafeCopyBuffer(m_rsiHandle, 0, 1, 1, rsi))
            return RejectSignal("VTPB_DATA_NOT_READY");

        double fast1 = fastEma[1], fast2 = fastEma[0];
        double slow1 = slowEma[5], slow6 = slowEma[0];
        double atr1  = atr[0];
        double adx1  = adx[0];
        double rsi1  = rsi[0];

        if(atr1 <= 0.0 || fast1 <= 0.0 || slow1 <= 0.0)
            return RejectSignal("VTPB_INVALID_INDICATORS");

        if(adx1 < m_minAdx)
            return RejectSignal("VTPB_ADX_FLAT");

        MqlRates rates[];
        ArraySetAsSeries(rates, true);
        if(CopyRates(m_symbol, m_timeframe, 1, 5, rates) < 5)
            return RejectSignal("VTPB_NO_RATES");

        double open1  = rates[0].open;
        double high1  = rates[0].high;
        double low1   = rates[0].low;
        double close1 = rates[0].close;
        double range1 = high1 - low1;

        double high2  = rates[1].high;
        double low2   = rates[1].low;
        double close2 = rates[1].close;

        if(range1 <= 0.0)
            return RejectSignal("VTPB_ZERO_RANGE");

        const bool trendUp   = (fast1 > slow1 && slow1 > slow6);
        const bool trendDown = (fast1 < slow1 && slow1 < slow6);
        if(!trendUp && !trendDown)
            return RejectSignal("VTPB_NO_TREND");

        bool isBuy = false;
        bool validSetup = false;

        if(trendUp)
        {
            bool dippedToValue = (low1 <= fast1 + 0.25 * atr1) || (low2 <= fast2 + 0.25 * atr1);
            bool structureIntact = (close1 > slow1 - 0.25 * atr1) && (close1 > fast1 - 0.15 * atr1);
            bool notOverextended = ((close1 - fast1) / atr1 <= 1.25);
            bool momentumReclaim = (close1 > open1 && close1 > close2 && ((close1 - low1) / range1) >= 0.55);
            bool rsiHealthy = (rsi1 >= 35.0 && rsi1 <= 68.0);

            if(dippedToValue && structureIntact && notOverextended && momentumReclaim && rsiHealthy)
            {
                isBuy = true;
                validSetup = true;
            }
        }
        else if(trendDown)
        {
            bool spikedToValue = (high1 >= fast1 - 0.25 * atr1) || (high2 >= fast2 - 0.25 * atr1);
            bool structureIntact = (close1 < slow1 + 0.25 * atr1) && (close1 < fast1 + 0.15 * atr1);
            bool notOverextended = ((fast1 - close1) / atr1 <= 1.25);
            bool momentumReclaim = (close1 < open1 && close1 < close2 && ((high1 - close1) / range1) >= 0.55);
            bool rsiHealthy = (rsi1 >= 32.0 && rsi1 <= 65.0);

            if(spikedToValue && structureIntact && notOverextended && momentumReclaim && rsiHealthy)
            {
                isBuy = false;
                validSetup = true;
            }
        }

        if(!validSetup)
            return RejectSignal("VTPB_NO_PULLBACK_RECLAIM");

        // Structural stop at 5-bar swing extreme + 0.35 ATR pad, clamped cleanly to [1.0, 2.2] ATR
        double execPrice = isBuy ? SymbolInfoDouble(m_symbol, SYMBOL_ASK) : SymbolInfoDouble(m_symbol, SYMBOL_BID);
        if(execPrice <= 0.0)
            return RejectSignal("VTPB_NO_PRICE");

        double swingExtreme = isBuy ? rates[0].low : rates[0].high;
        for(int k = 1; k < 5; k++)
        {
            if(isBuy) swingExtreme = MathMin(swingExtreme, rates[k].low);
            else      swingExtreme = MathMax(swingExtreme, rates[k].high);
        }

        double rawStop = isBuy ? (swingExtreme - 0.35 * atr1) : (swingExtreme + 0.35 * atr1);
        double stopDistance = MathAbs(execPrice - rawStop);
        stopDistance = MathMax(m_minSlAtr * atr1, MathMin(m_maxSlAtr * atr1, stopDistance));

        double stop   = isBuy ? (execPrice - stopDistance) : (execPrice + stopDistance);
        double targetDistance = stopDistance * m_rewardMultiple;
        double target = isBuy ? (execPrice + targetDistance) : (execPrice - targetDistance);

        const double point = PointSize();
        const long spreadPoints = SymbolInfoInteger(m_symbol, SYMBOL_SPREAD);
        const double spreadPrice = (point > 0.0) ? (double)spreadPoints * point : 0.0;

        if(!CSignalGuards::IsSignalTradable(execPrice, stop, target, spreadPrice))
            return RejectSignal("VTPB_NOT_TRADABLE");

        // Confidence scoring
        double score = 0.64;
        if(adx1 >= 25.0) score += 0.06;
        if(isBuy ? (close1 > fast1) : (close1 < fast1)) score += 0.05;
        if(MathAbs(fast1 - slow1) >= 0.8 * atr1) score += 0.05;
        if((MathAbs(close1 - open1) / range1) >= 0.55) score += 0.05;
        if(rsi1 >= 42.0 && rsi1 <= 58.0) score += 0.05;
        confidence = MathMin(0.90, score);

        if(confidence < m_minConfidence)
            return RejectSignal("VTPB_LOW_CONFIDENCE");

        STradeValidationRequest request;
        request.symbol = m_symbol;
        request.orderType = isBuy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
        request.lotSize = SymbolInfoDouble(m_symbol, SYMBOL_VOLUME_MIN);
        request.stopLossPips = (point > 0.0) ? (stopDistance / point) : 0.0;
        request.takeProfitPips = (point > 0.0) ? (targetDistance / point) : 0.0;
        request.confidence = confidence;
        request.strategy = GetName();
        request.clusterCode = "";

        SetProposedStops(request.stopLossPips, request.takeProfitPips);
        if(!ValidateWithRiskManager(request, "VTPB", confidence))
            return TRADE_SIGNAL_NONE;

        m_lastSignalBar = barTime;
        SetDecisionReasonTag(isBuy ? "VTPB_PULLBACK_BUY" : "VTPB_PULLBACK_SELL");

        ENUM_TRADE_SIGNAL sig = isBuy ? TRADE_SIGNAL_BUY : TRADE_SIGNAL_SELL;
        LogConsensusDiag(sig, StringFormat("ADX=%.1f RSI=%.1f EMA21=%.5f EMA55=%.5f", adx1, rsi1, fast1, slow1), confidence);

        PrintFormat("[VTPB] %s | %s | ADX=%.1f RSI=%.1f ATR=%.5f | stop=%.5f tp=%.5f | Conf=%.1f%%",
                    m_symbol, isBuy ? "BUY" : "SELL", adx1, rsi1, atr1, stop, target, confidence * 100.0);

        return sig;
    }
};

#endif // VOLATILITY_TREND_PULLBACK_STRATEGY_MQH
