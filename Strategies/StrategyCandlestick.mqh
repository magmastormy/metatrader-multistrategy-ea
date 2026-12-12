// StrategyCandlestick.mqh
#ifndef STRATEGY_CANDLESTICK_MQH
#define STRATEGY_CANDLESTICK_MQH

#property copyright "Copyright 2024"
#property strict

#include "../Core/Strategy/StrategyRuleFlags.mqh"
#include "../Core/Strategy/StrategyBase.mqh"
#include "../Core/Visualization/ChartDrawingManager.mqh"
#include "../Core/Risk/UnifiedRiskManager.mqh"
#include "../Core/Utils/SignalGuards.mqh"
#include "CandlestickFiles/CandleAnalyzer.mqh"
#include "CandlestickFiles/PinBarDetector.mqh"
#include "CandlestickFiles/EngulfingDetector.mqh"
#include "CandlestickFiles/DojiDetector.mqh"
#include "CandlestickFiles/HammerDetector.mqh"
#include "CandlestickFiles/StarDetector.mqh"
#include "CandlestickFiles/HaramiDetector.mqh"
#include "CandlestickFiles/ThreeSoldiersDetector.mqh"
#include "CandlestickFiles/PiercingDetector.mqh"
#include "CandlestickFiles/CandleConfluenceScorer.mqh"

enum ENUM_CANDLE_PATTERN
{
    PATTERN_NONE = 0,
    PATTERN_PINBAR_BULL,
    PATTERN_PINBAR_BEAR,
    PATTERN_ENGULFING_BULL,
    PATTERN_ENGULFING_BEAR,
    PATTERN_DOJI_STANDARD,
    PATTERN_DOJI_DRAGONFLY,
    PATTERN_DOJI_GRAVESTONE,
    PATTERN_HAMMER,
    PATTERN_INVERTED_HAMMER,
    PATTERN_SHOOTING_STAR,
    PATTERN_MORNING_STAR,
    PATTERN_EVENING_STAR,
    PATTERN_HARAMI_BULL,
    PATTERN_HARAMI_BEAR,
    PATTERN_THREE_WHITE_SOLDIERS,
    PATTERN_THREE_BLACK_CROWS,
    PATTERN_PIERCING_LINE,
    PATTERN_DARK_CLOUD
};

// Multi-pattern candlestick detection, each pattern gated by a confluence score.
class CStrategyCandlestick : public CStrategyBase
{
private:
    CCandleAnalyzer   m_analyzer;
    CPinBarDetector   m_pinBar;
    CEngulfingDetector m_engulfing;
    CDojiDetector          m_doji;
    CHammerDetector        m_hammer;
    CStarDetector          m_star;
    CHaramiDetector        m_harami;
    CThreeSoldiersDetector m_threeSoldiers;
    CPiercingDetector      m_piercing;
    CCandleConfluenceScorer m_confluence;

    int               m_ema8Handle;
    int               m_ema21Handle;

    bool              m_requireTrendAlignment;
    CChartDrawingManager* m_drawingManager;
    bool              m_drawOnChartSymbolOnly;
    int               m_atrHandle;
    int               m_ema50Handle;
    int               m_ema200Handle;

public:
    CStrategyCandlestick(int magic = 0) : CStrategyBase("Candlestick Patterns", magic),
        m_requireTrendAlignment(true),
        m_drawingManager(NULL),
        m_drawOnChartSymbolOnly(true),
        m_atrHandle(INVALID_HANDLE),
        m_ema50Handle(INVALID_HANDLE),
        m_ema200Handle(INVALID_HANDLE),
        m_ema8Handle(INVALID_HANDLE),
        m_ema21Handle(INVALID_HANDLE)
    {
        m_strategyPrefix = "CANDLESTICK";
        m_weight = 1.5;
        OverrideMinConfidence(0.60);
        m_lastDecisionReasonTag = "CANDLE_UNSET";
    }
    ~CStrategyCandlestick() { if(m_drawingManager != NULL) { delete m_drawingManager; m_drawingManager = NULL; } }

    virtual bool Init(const string symbol, const ENUM_TIMEFRAMES timeframe, void* tradeManagerPtr, void* positionSizerPtr, void* unifiedRiskManagerPtr = NULL) override
    {
        if(!CStrategyBase::Init(symbol, timeframe, tradeManagerPtr, positionSizerPtr, unifiedRiskManagerPtr))
        {
            m_lastDecisionReasonTag = "CANDLE_INIT_FAILED";
            return false;
        }

        // ATR normalizes pattern size
        m_atrHandle = CIndicatorManager::Instance().GetATRHandle(m_symbol, m_timeframe, 14);
        if(m_atrHandle == INVALID_HANDLE)
        {
            Print("[CANDLESTICK] Failed to create ATR handle");
            m_lastDecisionReasonTag = "CANDLE_INIT_FAILED";
            return false;
        }

        // EMA50/EMA200 back the optional trend-alignment gate
        if(m_requireTrendAlignment)
        {
            m_ema50Handle = CIndicatorManager::Instance().GetMAHandle(m_symbol, m_timeframe, 50, 0, MODE_EMA, PRICE_CLOSE);
            m_ema200Handle = CIndicatorManager::Instance().GetMAHandle(m_symbol, m_timeframe, 200, 0, MODE_EMA, PRICE_CLOSE);

            if(m_ema50Handle == INVALID_HANDLE || m_ema200Handle == INVALID_HANDLE)
            {
                Print("[CANDLESTICK] Failed to create EMA handles");
                m_atrHandle = INVALID_HANDLE;
                m_lastDecisionReasonTag = "CANDLE_INIT_FAILED";
                return false;
            }
        }

        // EMA8/EMA21 feed the confluence score's short-term trend alignment
        m_ema8Handle = CIndicatorManager::Instance().GetMAHandle(m_symbol, m_timeframe, 8, 0, MODE_EMA, PRICE_CLOSE);
        m_ema21Handle = CIndicatorManager::Instance().GetMAHandle(m_symbol, m_timeframe, 21, 0, MODE_EMA, PRICE_CLOSE);

        if(!m_analyzer.Initialize(m_symbol, m_timeframe))
        {
            m_lastDecisionReasonTag = "CANDLE_INIT_FAILED";
            Print("[CANDLESTICK] Failed to initialize candle analyzer");

            m_atrHandle = INVALID_HANDLE;
            m_ema50Handle = INVALID_HANDLE;
            m_ema200Handle = INVALID_HANDLE;
            return false;
        }

        m_pinBar.SetAnalyzer(&m_analyzer);
        m_engulfing.SetAnalyzer(&m_analyzer);
        m_doji.SetAnalyzer(&m_analyzer);
        m_hammer.SetAnalyzer(&m_analyzer);
        m_star.SetAnalyzer(&m_analyzer);
        m_harami.SetAnalyzer(&m_analyzer);
        m_threeSoldiers.SetAnalyzer(&m_analyzer);
        m_piercing.SetAnalyzer(&m_analyzer);

        m_drawingManager = new CChartDrawingManager();
        if(m_drawingManager != NULL)
        {
            m_drawingManager.Initialize(m_symbol, m_timeframe, "CANDLE");
        }

        PrintFormat("[CANDLESTICK] Strategy initialized for %s on %s (ATR: %d, EMA50: %d, EMA200: %d)",
                   m_symbol, EnumToString(m_timeframe), m_atrHandle, m_ema50Handle, m_ema200Handle);
        m_lastDecisionReasonTag = "CANDLE_INITIALIZED";
        return true;
    }

    virtual void Deinit() override
    {
        // Indicator handles belong to CIndicatorManager: nothing to release here
        m_atrHandle = INVALID_HANDLE;
        m_ema50Handle = INVALID_HANDLE;
        m_ema200Handle = INVALID_HANDLE;
        m_ema8Handle = INVALID_HANDLE;
        m_ema21Handle = INVALID_HANDLE;

        if(m_drawingManager != NULL)
            m_drawingManager.CleanupAll();

        CStrategyBase::Deinit();

        m_lastDecisionReasonTag = "CANDLE_DEINIT";
    }

    virtual void OnNewBar(const string symbol, const ENUM_TIMEFRAMES timeframe) override
    {
        // Object cleanup runs for any symbol/timeframe; the base applies its own match check
        if(m_drawingManager != NULL)
            m_drawingManager.CleanupOldObjects();
        CStrategyBase::OnNewBar(symbol, timeframe);
    }

    virtual double CalculateStopLoss(ENUM_TRADE_SIGNAL signal, double entryPrice, double atr)
    {
        // ATR=0 means the indicator is not ready: fall back to the broker's stops level
        if(atr <= 0.0)
        {
            double stopsLevel = (double)SymbolInfoInteger(m_symbol, SYMBOL_TRADE_STOPS_LEVEL);
            double point = SymbolInfoDouble(m_symbol, SYMBOL_POINT);
            if(stopsLevel > 0 && point > 0)
                atr = stopsLevel * point * 3.0;  // 3x stops level as ATR proxy
            else
            {
                // No ATR and no stops level: reject (0.0 fails the SL > 0 check downstream)
                return 0.0;
            }
        }

        int barIndex = 1;

        double prices[5];
        if(CopyLow(m_symbol, m_timeframe, 1, 5, prices) < 5)
        {
            double sl = (signal == TRADE_SIGNAL_BUY) ? entryPrice - (atr * 2.0) : entryPrice + (atr * 2.0);
            // Under 5 bars of history: 2x ATR fallback, SL must still clear the entry
            if(signal == TRADE_SIGNAL_BUY && sl >= entryPrice)
                return 0.0;
            if(signal == TRADE_SIGNAL_SELL && sl <= entryPrice)
                return 0.0;
            return sl;
        }

        double slDistance = atr * 1.5;

        if(signal == TRADE_SIGNAL_BUY)
        {
            int minIdx = ArrayMinimum(prices);
            double swingLow = prices[minIdx];

            // Pad below the swing by max(10 points, 15% ATR): on synthetics 10 points is
            // ~0.10 price units, so an unpadded stop sits ON the swing low inside noise.
            double sl = swingLow - MathMax(SymbolInfoDouble(m_symbol, SYMBOL_POINT) * 10, atr * 0.15);

            // Distance above 3x ATR is clamped back to 2x ATR
            if(entryPrice - sl > atr * 3.0)
                sl = entryPrice - (atr * 2.0);

            // Final validation: SL must be below entry price for BUY
            if(sl >= entryPrice)
                return 0.0;

            return sl;
        }
        else if(signal == TRADE_SIGNAL_SELL)
        {
            double highPrices[5];
            if(CopyHigh(m_symbol, m_timeframe, 1, 5, highPrices) < 5)
            {
                double sl = entryPrice + (atr * 2.0);
                if(sl <= entryPrice)
                    return 0.0;
                return sl;
            }

            int maxIdx = ArrayMaximum(highPrices);
            double swingHigh = highPrices[maxIdx];

            // Pad above the swing by max(10 points, 15% ATR) - see the BUY branch
            double sl = swingHigh + MathMax(SymbolInfoDouble(m_symbol, SYMBOL_POINT) * 10, atr * 0.15);

            // Same 3x ATR clamp as BUY
            if(sl - entryPrice > atr * 3.0)
                sl = entryPrice + (atr * 2.0);

            // Final validation: SL must be above entry price for SELL
            if(sl <= entryPrice)
                return 0.0;

            return sl;
        }

        return 0.0;
    }

    virtual double CalculateTakeProfit(ENUM_TRADE_SIGNAL signal, double entryPrice, double sl)
    {
        double slDistance = MathAbs(entryPrice - sl);
        double riskReward = 2.5;

        if(signal == TRADE_SIGNAL_BUY)
            return entryPrice + (slDistance * riskReward);
        else if(signal == TRADE_SIGNAL_SELL)
            return entryPrice - (slDistance * riskReward);

        return 0.0;
    }

    virtual ENUM_STRATEGY_TYPE GetType() const override
    {
        return STRATEGY_CANDLESTICK;
    }

    void SetMinConfidence(double conf) { m_minConfidence = conf; }
    void SetRequireTrendAlignment(bool req) { m_requireTrendAlignment = req; }

protected:
    virtual ENUM_TRADE_SIGNAL ExecuteSignal(double &confidence) override
    {
        confidence = 0.0;
        m_lastDecisionReasonTag = "CANDLE_UNSET";
        int barIndex = 1;

        // Evaluation order is the precedence: 3-candle patterns win over 2-candle,
        // which win over 1-candle.
        SStarPattern star;
        if(m_star.DetectStar(barIndex, star))
        {
            int score = BuildConfluenceScore(true, star.patternPrice, star.isBullish, barIndex);
            if(m_confluence.HasSignal())
            {
                // Strength and confluence blend 50/50: their product (0.5-0.95 x 0.7-1.0)
                // put most detections under consumer confidence floors, starving vote volume.
                confidence = (0.5 * star.strength + 0.5 * m_confluence.GetConfidence());
                DrawPatternSignal(star.time, star.patternPrice, confidence, star.isBullish,
                                  star.type == STAR_MORNING ? "Morning Star" : "Evening Star");
                PrintFormat("[CANDLE-PATTERN] %s | %s | Score=%d/100 | %s",
                           m_symbol, star.isBullish ? "Morning Star" : "Evening Star",
                           score, m_confluence.GetBreakdown());
                return ValidateAndReturnSignal(star.isBullish, star.patternPrice, confidence, barIndex,
                                               star.isBullish ? "CANDLE_MORNING_STAR" : "CANDLE_EVENING_STAR");
            }
        }

        SThreeSoldiersPattern soldiers;
        if(m_threeSoldiers.DetectThreeSoldiers(barIndex, soldiers))
        {
            int score = BuildConfluenceScore(true, soldiers.patternPrice, soldiers.isBullish, barIndex);
            if(m_confluence.HasSignal())
            {
                confidence = (0.5 * soldiers.strength + 0.5 * m_confluence.GetConfidence());
                DrawPatternSignal(soldiers.time, soldiers.patternPrice, confidence, soldiers.isBullish,
                                  soldiers.isBullish ? "Three White Soldiers" : "Three Black Crows");
                PrintFormat("[CANDLE-PATTERN] %s | %s | Score=%d/100 | %s",
                           m_symbol, soldiers.isBullish ? "Three White Soldiers" : "Three Black Crows",
                           score, m_confluence.GetBreakdown());
                return ValidateAndReturnSignal(soldiers.isBullish, soldiers.patternPrice, confidence, barIndex,
                                               soldiers.isBullish ? "CANDLE_THREE_SOLDIERS" : "CANDLE_THREE_CROWS");
            }
        }

        // Everything below is a one- or two-bar pattern.
        if(g_strategyRules.candleThreeBarOnly)
        {
            m_lastDecisionReasonTag = "CANDLE_NO_THREE_BAR_PATTERN";
            return TRADE_SIGNAL_NONE;
        }

        SEngulfingPattern engulfing;
        if(m_engulfing.DetectEngulfing(barIndex, engulfing))
        {
            int score = BuildConfluenceScore(true, engulfing.engulfingClose, engulfing.isBullish, barIndex);
            if(m_confluence.HasSignal())
            {
                confidence = (0.5 * engulfing.strength + 0.5 * m_confluence.GetConfidence());
                DrawPatternSignal(engulfing.time, engulfing.engulfingClose, confidence, engulfing.isBullish, "Engulfing");
                PrintFormat("[CANDLE-PATTERN] %s | Engulfing %s | Score=%d/100 | %s",
                           m_symbol, engulfing.isBullish ? "BULL" : "BEAR",
                           score, m_confluence.GetBreakdown());
                return ValidateAndReturnSignal(engulfing.isBullish, engulfing.engulfingClose, confidence, barIndex,
                                               engulfing.isBullish ? "CANDLE_ENGULFING_BUY" : "CANDLE_ENGULFING_SELL");
            }
            else
            {
                m_lastDecisionReasonTag = "CANDLE_ENGULFING_LOW_CONFLUENCE";
            }
        }

        SHaramiPattern harami;
        if(m_harami.DetectHarami(barIndex, harami))
        {
            int score = BuildConfluenceScore(true, harami.patternPrice, harami.isBullish, barIndex);
            if(m_confluence.HasSignal())
            {
                confidence = (0.5 * harami.strength + 0.5 * m_confluence.GetConfidence());
                DrawPatternSignal(harami.time, harami.patternPrice, confidence, harami.isBullish,
                                  harami.isBullish ? "Bullish Harami" : "Bearish Harami");
                PrintFormat("[CANDLE-PATTERN] %s | Harami %s | Score=%d/100 | %s",
                           m_symbol, harami.isBullish ? "BULL" : "BEAR",
                           score, m_confluence.GetBreakdown());
                return ValidateAndReturnSignal(harami.isBullish, harami.patternPrice, confidence, barIndex,
                                               harami.isBullish ? "CANDLE_HARAMI_BUY" : "CANDLE_HARAMI_SELL");
            }
        }

        SPiercingPattern piercing;
        if(m_piercing.DetectPiercing(barIndex, piercing))
        {
            int score = BuildConfluenceScore(true, piercing.patternPrice, piercing.isBullish, barIndex);
            if(m_confluence.HasSignal())
            {
                confidence = (0.5 * piercing.strength + 0.5 * m_confluence.GetConfidence());
                DrawPatternSignal(piercing.time, piercing.patternPrice, confidence, piercing.isBullish,
                                  piercing.isBullish ? "Piercing Line" : "Dark Cloud Cover");
                PrintFormat("[CANDLE-PATTERN] %s | %s | Score=%d/100 | %s",
                           m_symbol, piercing.isBullish ? "Piercing Line" : "Dark Cloud",
                           score, m_confluence.GetBreakdown());
                return ValidateAndReturnSignal(piercing.isBullish, piercing.patternPrice, confidence, barIndex,
                                               piercing.isBullish ? "CANDLE_PIERCING_BUY" : "CANDLE_DARK_CLOUD_SELL");
            }
        }

        SPinBar pinBar;
        if(m_pinBar.DetectPinBar(barIndex, pinBar))
        {
            bool isBullishPin = (pinBar.type == PIN_BAR_BULLISH);
            int score = BuildConfluenceScore(true, pinBar.nosePrice, isBullishPin, barIndex);
            if(m_confluence.HasSignal())
            {
                confidence = (0.5 * pinBar.strength + 0.5 * m_confluence.GetConfidence());
                DrawPatternSignal(pinBar.time, pinBar.nosePrice, confidence, isBullishPin, "Pin Bar");
                PrintFormat("[CANDLE-PATTERN] %s | Pin Bar %s | Score=%d/100 | %s",
                           m_symbol, isBullishPin ? "BULL" : "BEAR",
                           score, m_confluence.GetBreakdown());
                return ValidateAndReturnSignal(isBullishPin, pinBar.nosePrice, confidence, barIndex,
                                               isBullishPin ? "CANDLE_PINBAR_BUY" : "CANDLE_PINBAR_SELL");
            }
            else
            {
                m_lastDecisionReasonTag = "CANDLE_PINBAR_LOW_CONFLUENCE";
            }
        }

        SHammerPattern hammer;
        if(m_hammer.DetectHammer(barIndex, hammer))
        {
            int score = BuildConfluenceScore(true, hammer.patternPrice, hammer.isBullish, barIndex);
            if(m_confluence.HasSignal())
            {
                confidence = (0.5 * hammer.strength + 0.5 * m_confluence.GetConfidence());
                DrawPatternSignal(hammer.time, hammer.patternPrice, confidence, hammer.isBullish,
                                  hammer.type == HAMMER_SHOOTING_STAR ? "Shooting Star" : "Hammer");
                PrintFormat("[CANDLE-PATTERN] %s | %s | Score=%d/100 | %s",
                           m_symbol, hammer.type == HAMMER_SHOOTING_STAR ? "Shooting Star" : "Hammer",
                           score, m_confluence.GetBreakdown());
                return ValidateAndReturnSignal(hammer.isBullish, hammer.patternPrice, confidence, barIndex,
                                               hammer.isBullish ? "CANDLE_HAMMER_BUY" : "CANDLE_SHOOTING_STAR_SELL");
            }
        }

        SDojiPattern doji;
        if(m_doji.DetectDoji(barIndex, doji))
        {
            int score = BuildConfluenceScore(true, doji.patternPrice, doji.isBullish, barIndex);
            if(m_confluence.HasSignal())
            {
                confidence = (0.5 * doji.strength + 0.5 * m_confluence.GetConfidence());
                DrawPatternSignal(doji.time, doji.patternPrice, confidence, doji.isBullish,
                                  doji.type == DOJI_DRAGONFLY ? "Dragonfly Doji" :
                                  doji.type == DOJI_GRAVESTONE ? "Gravestone Doji" : "Doji");
                PrintFormat("[CANDLE-PATTERN] %s | %s | Score=%d/100 | %s",
                           m_symbol, EnumToString(doji.type),
                           score, m_confluence.GetBreakdown());
                return ValidateAndReturnSignal(doji.isBullish, doji.patternPrice, confidence, barIndex,
                                               doji.isBullish ? "CANDLE_DOJI_BUY" : "CANDLE_DOJI_SELL");
            }
        }

        if(m_lastDecisionReasonTag == "CANDLE_UNSET")
            m_lastDecisionReasonTag = "CANDLE_NO_PATTERN";

        return TRADE_SIGNAL_NONE;
    }

private:
    ENUM_TRADE_SIGNAL ValidateAndReturnSignal(bool isBullish, double patternPrice, double &confidence, int barIndex, const string reasonTag)
    {
        double atr = GetATR(barIndex);
        double sl = CalculateStopLoss(isBullish ? TRADE_SIGNAL_BUY : TRADE_SIGNAL_SELL, patternPrice, atr);
        if(sl <= 0.0 || sl == patternPrice)
            return RejectSignal("CANDLE_SL_INVALID");

        double tp = CalculateTakeProfit(isBullish ? TRADE_SIGNAL_BUY : TRADE_SIGNAL_SELL, patternPrice, sl);

        // A pattern whose stop and target leave less than 1R on the table, or whose stop is thinner
        // than twice the spread, is refused before the risk gate rather than sized around.
        double point = SymbolInfoDouble(m_symbol, SYMBOL_POINT);
        long spreadPoints = SymbolInfoInteger(m_symbol, SYMBOL_SPREAD);
        double spreadPrice = (point > 0) ? (double)spreadPoints * point : 0.0;
        // patternPrice is the pattern bar's price, not the fill: measure the tradability guard and
        // the pip distances off the live execution side so a drifted market cannot smuggle an
        // inverted or understated stop through the gate.
        double execPrice = isBullish ? SymbolInfoDouble(m_symbol, SYMBOL_ASK)
                                     : SymbolInfoDouble(m_symbol, SYMBOL_BID);
        if(execPrice <= 0.0) return RejectSignal("CANDLE_NO_PRICE");
        if(!CSignalGuards::IsSignalTradable(execPrice, sl, tp, spreadPrice))
            return RejectSignal("CANDLE_NOT_TRADABLE");

        STradeValidationRequest request;
        request.symbol = m_symbol;
        request.orderType = isBullish ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
        request.lotSize = SymbolInfoDouble(m_symbol, SYMBOL_VOLUME_MIN);
        request.stopLossPips = (sl > 0) ? MathAbs(execPrice - sl) / SymbolInfoDouble(m_symbol, SYMBOL_POINT) : 0;
        request.takeProfitPips = (tp > 0) ? MathAbs(tp - execPrice) / SymbolInfoDouble(m_symbol, SYMBOL_POINT) : 0;
        request.confidence = confidence;
        request.strategy = GetName();
        request.clusterCode = "";

        SetProposedStops(request.stopLossPips, request.takeProfitPips); // proposed stops must be published before risk gating
        if(!ValidateWithRiskManager(request, "CANDLE", confidence))
            return TRADE_SIGNAL_NONE;

        PrintFormat("[CONSENSUS-DIAG] %s | %s | Pattern: %s | Conf: %.1f%% | Weight: %.2f | Confluence: %d | Reason: %s",
                   m_symbol,
                   isBullish ? "BUY" : "SELL",
                   reasonTag,
                   confidence * 100.0,
                   m_weight,
                   m_confluence.GetScore(),
                   reasonTag);

        m_lastDecisionReasonTag = reasonTag;
        return isBullish ? TRADE_SIGNAL_BUY : TRADE_SIGNAL_SELL;
    }

    double GetATR(int barIndex)
    {
        if(m_atrHandle == INVALID_HANDLE)
            return 0.0;

        double atrBuffer[1];
        if(CopyBuffer(m_atrHandle, 0, barIndex, 1, atrBuffer) > 0)
            return atrBuffer[0];

        return 0.0;
    }

    void DrawPatternSignal(datetime time, double price, double strength, bool isBullish, const string patternName)
    {
        if(m_drawingManager == NULL)
            return;
        if(m_drawOnChartSymbolOnly && m_symbol != _Symbol)
            return;

        m_drawingManager.DrawEntrySignal(time, price, isBullish, strength, "Candlestick", patternName);
    }

    bool IsAtKeyLevel(double patternPrice, int barIndex)
    {
        double atr = GetATR(barIndex);
        if(atr <= 0) return false;

        // Within 0.3*ATR of EMA21 or EMA50 counts as a key level
        if(m_ema21Handle != INVALID_HANDLE)
        {
            double ema21[1];
            if(CopyBuffer(m_ema21Handle, 0, barIndex, 1, ema21) > 0)
            {
                if(MathAbs(patternPrice - ema21[0]) < atr * 0.3)
                    return true;
            }
        }

        if(m_ema50Handle != INVALID_HANDLE)
        {
            double ema50[1];
            if(CopyBuffer(m_ema50Handle, 0, barIndex, 1, ema50) > 0)
            {
                if(MathAbs(patternPrice - ema50[0]) < atr * 0.3)
                    return true;
            }
        }

        // Otherwise the last 20 bars of swing highs/lows act as the S/R proxy, same 0.3*ATR proximity
        double highs[20], lows[20];
        if(CopyHigh(m_symbol, m_timeframe, 1, 20, highs) >= 20 &&
           CopyLow(m_symbol, m_timeframe, 1, 20, lows) >= 20)
        {
            for(int i = 0; i < 20; i++)
            {
                if(MathAbs(patternPrice - highs[i]) < atr * 0.3)
                    return true;
                if(MathAbs(patternPrice - lows[i]) < atr * 0.3)
                    return true;
            }
        }

        return false;
    }

    bool IsShortTermTrendAligned(bool isBullish, int barIndex)
    {
        // Fail closed on missing EMA8/EMA21: this feeds a confluence point, so returning
        // true would grant alignment to trades the filter never vetted.
        if(m_ema8Handle == INVALID_HANDLE || m_ema21Handle == INVALID_HANDLE)
            return false;

        double ema8[1], ema21[1];
        if(CopyBuffer(m_ema8Handle, 0, barIndex, 1, ema8) <= 0 ||
           CopyBuffer(m_ema21Handle, 0, barIndex, 1, ema21) <= 0)
            return false;

        if(isBullish)
            return ema8[0] > ema21[0];
        else
            return ema8[0] < ema21[0];
    }

    int BuildConfluenceScore(bool patternValid, double patternPrice, bool isBullish, int barIndex)
    {
        m_confluence.Reset();
        m_confluence.AddValidPattern(patternValid);
        m_confluence.AddAtKeyLevel(IsAtKeyLevel(patternPrice, barIndex));
        m_confluence.AddTrendAligned(IsShortTermTrendAligned(isBullish, barIndex));
        return m_confluence.GetScore();
    }
};

#endif // STRATEGY_CANDLESTICK_MQH

