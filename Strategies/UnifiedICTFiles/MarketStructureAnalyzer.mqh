// ICT market structure for the Unified ICT strategy: swings, BMS/ISP, HTF-MTF-LTF multiplex.
#property copyright "Copyright 2025, Multi-Strategy EA"
#property version   "1.00"
#property strict

#ifndef UICT_MARKET_STRUCTURE_ANALYZER_MQH
#define UICT_MARKET_STRUCTURE_ANALYZER_MQH

#include "../../Core/Utils/Instruments.mqh"
// CIndicatorManager owns the ATR handles the multiplex analysis asks for; this header must carry the
// declaration rather than inherit it from the includer's include order.
#include "../../IndicatorManager.mqh"

enum ENUM_BMS_TYPE
{
    BMS_NONE = 0,
    BMS_MINOR,
    BMS_SIGNIFICANT,
    BMS_MAJOR
};

enum ENUM_STRUCTURE_BREAK_TYPE
{
    STRUCT_BREAK_NONE = 0,
    STRUCT_BREAK_BOS,           // Break of Structure — trend continuation
    STRUCT_BREAK_CHOCH,         // Change of Character — potential reversal
    STRUCT_BREAK_CHOCH_CONFIRMED  // CHoCH confirmed by follow-through (used for entry)
};

struct SStructuralPoint
{
    datetime time;
    double   price;
    int      barIndex;
    bool     isHigh;
    double   strength;
    bool     isValid;
    bool     isBroken;
    
    SStructuralPoint() : time(0), price(0), barIndex(0), isHigh(false),
                        strength(0), isValid(false), isBroken(false) {}
};

struct SMarketStructure
{
    double currentHigh;
    double currentLow;
    double previousHigh;
    double previousLow;

    bool isBullishStructure;
    bool isBearishStructure;
    bool isConsolidating;

    ENUM_BMS_TYPE lastBMSType;
    datetime lastBMSTime;
    double lastBMSPrice;

    int consecutiveBMS;

    ENUM_STRUCTURE_BREAK_TYPE lastBreakType;
    bool lastBreakWasCHoCH;                   // mirrors lastBreakType for the break setters below
    bool lastBreakWasBOS;
    int chochCount;                           // several CHoCH = strong reversal
    int bosCount;
    datetime lastChochTime;
    datetime lastBosTime;
    double lastBreakPrice;

    SMarketStructure() : currentHigh(0), currentLow(0), previousHigh(0), previousLow(0),
                        isBullishStructure(false), isBearishStructure(false), isConsolidating(true),
                        lastBMSType(BMS_NONE), lastBMSTime(0), lastBMSPrice(0),
                        consecutiveBMS(0),
                        lastBreakType(STRUCT_BREAK_NONE), lastBreakWasCHoCH(false),
                        lastBreakWasBOS(false), chochCount(0), bosCount(0),
                        lastChochTime(0), lastBosTime(0), lastBreakPrice(0) {}
};

struct STFStructure
{
    ENUM_TIMEFRAMES timeframe;
    bool isBullish;
    bool isBearish;
    bool isConsolidating;
    double strength;
    
    STFStructure() : timeframe(PERIOD_CURRENT), isBullish(false), isBearish(false),
                    isConsolidating(true), strength(0) {}
};

class CMarketStructureAnalyzer
{
private:
    string              m_symbol;
    ENUM_TIMEFRAMES     m_timeframe;
    
    SStructuralPoint    m_highs[];
    SStructuralPoint    m_lows[];
    int                 m_highCount;
    int                 m_lowCount;
    
    SMarketStructure    m_structure;
    
    STFStructure        m_htf;
    STFStructure        m_mtf;
    STFStructure        m_ltf;
    
    int                 m_swingStrength;
    
    int                 m_atrHandle;
    int                 m_htfAtrHandle;
    int                 m_ltfAtrHandle;
    
    void                FindStructuralPoints(int lookback);
    bool                HasMomentum();
    bool                HasVolume();
    ENUM_TIMEFRAMES     GetHigherTF(ENUM_TIMEFRAMES tf);
    ENUM_TIMEFRAMES     GetLowerTF(ENUM_TIMEFRAMES tf);
    void                AnalyzeStructure(STFStructure &tfStruct);
    
public:
                        CMarketStructureAnalyzer();
                       ~CMarketStructureAnalyzer();
    
    double              GetATR(int period);
    bool                Initialize(const string symbol, ENUM_TIMEFRAMES timeframe, int swingStrength = 3);
    void                Update();
    
    ENUM_BMS_TYPE       DetectBMS();
    bool                HasStructureBreak();
    bool                HasBMS(int maxBarsAgo = 5);
    
    void                UpdateMultiplexStructure();
    bool                IsCISD(const ENUM_POSITION_TYPE direction, const int barShift = 1);
    bool                HasRecentBullishCISD(const int maxBarsAgo = 3);
    bool                HasRecentBearishCISD(const int maxBarsAgo = 3);
    
    bool                IsBullishStructure() const { return m_structure.isBullishStructure; }
    bool                IsBearishStructure() const { return m_structure.isBearishStructure; }
    int                 GetConsecutiveBMS() const { return m_structure.consecutiveBMS; }

    bool WasLastBreakCHoCH() const { return m_structure.lastBreakWasCHoCH; }
    bool WasLastBreakBOS()   const { return m_structure.lastBreakWasBOS; }

    bool                DetectFastCHOCH(bool &bullishBreak); // same, reporting the break direction
    bool                DetectCISDDisplacement();        // Displacement > 1.5 ATR = CISD confirmation
    double              GetSwingHighLevel(int lookback = 20);
    double              GetSwingLowLevel(int lookback = 20);
};

CMarketStructureAnalyzer::CMarketStructureAnalyzer() :
    m_symbol(""),
    m_timeframe(PERIOD_CURRENT),
    m_highCount(0),
    m_lowCount(0),
    m_swingStrength(3),
    m_atrHandle(INVALID_HANDLE),
    m_htfAtrHandle(INVALID_HANDLE),
    m_ltfAtrHandle(INVALID_HANDLE)
{
    ArrayResize(m_highs, 0);
    ArrayResize(m_lows, 0);
}

CMarketStructureAnalyzer::~CMarketStructureAnalyzer()
{
    ArrayFree(m_highs);
    ArrayFree(m_lows);
}

bool CMarketStructureAnalyzer::Initialize(const string symbol, ENUM_TIMEFRAMES timeframe, int swingStrength)
{
    m_symbol = symbol;
    m_timeframe = timeframe;
    m_swingStrength = swingStrength;
    
    m_structure = SMarketStructure();
    
    // CIndicatorManager owns these handles and releases them
    CIndicatorManager* indManager = CIndicatorManager::Instance();
    if(indManager != NULL)
    {
        m_atrHandle = indManager.GetATRHandle(m_symbol, m_timeframe, 14);
        m_htfAtrHandle = indManager.GetATRHandle(m_symbol, GetHigherTF(m_timeframe), 14);
        m_ltfAtrHandle = indManager.GetATRHandle(m_symbol, GetLowerTF(m_timeframe), 14);
    }
    
    return true;
}

void CMarketStructureAnalyzer::Update()
{
    // Warmup guard: only require chart ATR readiness (htf/ltf may have fewer bars on short histories)
    if(m_atrHandle != INVALID_HANDLE && BarsCalculated(m_atrHandle) < 30) return;
    
    FindStructuralPoints(100);
    DetectBMS();
    UpdateMultiplexStructure();
}

void CMarketStructureAnalyzer::FindStructuralPoints(int lookback)
{
    m_highCount = 0;
    m_lowCount = 0;
    ArrayResize(m_highs, 0);
    ArrayResize(m_lows, 0);
    
    double high[], low[];
    datetime time[];
    ArraySetAsSeries(high, true);
    ArraySetAsSeries(low, true);
    ArraySetAsSeries(time, true);
    
    // Start at shift 1: the forming bar would repaint swing points.
    if(CopyHigh(m_symbol, m_timeframe, 1, lookback, high) <= 0) return;
    if(CopyLow(m_symbol, m_timeframe, 1, lookback, low) <= 0) return;
    if(CopyTime(m_symbol, m_timeframe, 1, lookback, time) <= 0) return;
    
    int str = m_swingStrength;
    
    // A swing high must be strictly higher than m_swingStrength bars on both sides
    for(int i = str; i < lookback - str; i++)
    {
        bool isSwingHigh = true;
        for(int j = 1; j <= str; j++)
        {
            if(high[i] <= high[i-j] || high[i] <= high[i+j])
            {
                isSwingHigh = false;
                break;
            }
        }
        
        if(isSwingHigh)
        {
            ArrayResize(m_highs, m_highCount + 1);
            m_highs[m_highCount].time = time[i];
            m_highs[m_highCount].price = high[i];
            m_highs[m_highCount].barIndex = i;
            m_highs[m_highCount].isHigh = true;
            m_highs[m_highCount].isValid = true;
            m_highCount++;
        }
    }
    
    for(int i = str; i < lookback - str; i++)
    {
        bool isSwingLow = true;
        for(int j = 1; j <= str; j++)
        {
            if(low[i] >= low[i-j] || low[i] >= low[i+j])
            {
                isSwingLow = false;
                break;
            }
        }
        
        if(isSwingLow)
        {
            ArrayResize(m_lows, m_lowCount + 1);
            m_lows[m_lowCount].time = time[i];
            m_lows[m_lowCount].price = low[i];
            m_lows[m_lowCount].barIndex = i;
            m_lows[m_lowCount].isHigh = false;
            m_lows[m_lowCount].isValid = true;
            m_lowCount++;
        }
    }
    
    // m_highs/m_lows fill newest-first (as-series scan), so [0] is the current swing
    if(m_highCount >= 2)
    {
        m_structure.currentHigh = m_highs[0].price;
        m_structure.previousHigh = m_highs[1].price;
    }
    
    if(m_lowCount >= 2)
    {
        m_structure.currentLow = m_lows[0].price;
        m_structure.previousLow = m_lows[1].price;
    }
}


ENUM_BMS_TYPE CMarketStructureAnalyzer::DetectBMS()
{
    if(!HasStructureBreak())
        return BMS_NONE;
    
    // Classify by PeriodSeconds: always record the break timestamp/type so HasBMS()
    // sees valid structure breaks even on H1/H4+ without requiring 1.5x tick-volume spikes.
    int tfSeconds = PeriodSeconds(m_timeframe);

    if(tfSeconds <= PeriodSeconds(PERIOD_M15))
    {
        m_structure.lastBMSType = BMS_MINOR;
        m_structure.lastBMSTime = TimeCurrent();
        return BMS_MINOR;
    }
    else if(tfSeconds <= PeriodSeconds(PERIOD_H1))
    {
        m_structure.lastBMSType = HasMomentum() ? BMS_SIGNIFICANT : BMS_MINOR;
        m_structure.lastBMSTime = TimeCurrent();
        return m_structure.lastBMSType;
    }
    else
    {
        m_structure.lastBMSType = (HasMomentum() && HasVolume()) ? BMS_MAJOR : BMS_SIGNIFICANT;
        m_structure.lastBMSTime = TimeCurrent();
        return m_structure.lastBMSType;
    }
}

bool CMarketStructureAnalyzer::HasStructureBreak()
{
    // Shift 1 only: classifying breaks off the forming bar flipped the flags tick-by-tick.
    double close = iClose(m_symbol, m_timeframe, 1);
    if(close <= 0.0)
        return false;

    m_structure.lastBreakType = STRUCT_BREAK_NONE;
    m_structure.lastBreakWasCHoCH = false;
    m_structure.lastBreakWasBOS   = false;

    if(m_structure.isBullishStructure)
    {
        // Bullish: BOS = close above currentHigh, CHoCH = close below previousLow
        if(m_structure.currentHigh > 0.0 && close > m_structure.currentHigh)
        {
            m_structure.lastBreakType   = STRUCT_BREAK_BOS;
            m_structure.lastBreakWasBOS = true;
            m_structure.lastBMSPrice    = close;
            m_structure.lastBreakPrice  = close;
            m_structure.bosCount++;
            m_structure.lastBosTime     = TimeCurrent();
            m_structure.consecutiveBMS++;
            return true;
        }

        if(m_structure.previousLow > 0.0 && close < m_structure.previousLow)
        {
            m_structure.lastBreakType       = STRUCT_BREAK_CHOCH;
            m_structure.lastBreakWasCHoCH   = true;
            m_structure.lastBMSPrice        = close;
            m_structure.lastBreakPrice      = close;
            m_structure.chochCount++;
            m_structure.lastChochTime       = TimeCurrent();
            m_structure.isBullishStructure  = false;
            m_structure.isBearishStructure  = true;
            m_structure.isConsolidating     = false;
            m_structure.consecutiveBMS      = 1;
            return true;
        }
    }
    else if(m_structure.isBearishStructure)
    {
        // Bearish: BOS = close below currentLow, CHoCH = close above previousHigh
        if(m_structure.currentLow > 0.0 && close < m_structure.currentLow)
        {
            m_structure.lastBreakType   = STRUCT_BREAK_BOS;
            m_structure.lastBreakWasBOS = true;
            m_structure.lastBMSPrice    = close;
            m_structure.lastBreakPrice  = close;
            m_structure.bosCount++;
            m_structure.lastBosTime     = TimeCurrent();
            m_structure.consecutiveBMS++;
            return true;
        }

        if(m_structure.previousHigh > 0.0 && close > m_structure.previousHigh)
        {
            m_structure.lastBreakType       = STRUCT_BREAK_CHOCH;
            m_structure.lastBreakWasCHoCH   = true;
            m_structure.lastBMSPrice        = close;
            m_structure.lastBreakPrice      = close;
            m_structure.chochCount++;
            m_structure.lastChochTime       = TimeCurrent();
            m_structure.isBearishStructure  = false;
            m_structure.isBullishStructure  = true;
            m_structure.isConsolidating     = false;
            m_structure.consecutiveBMS      = 1;
            return true;
        }
    }
    else
    {
        // Consolidating — any breakout is treated as CHoCH (new structure forming)
        if(m_structure.currentHigh > 0.0 && close > m_structure.currentHigh)
        {
            m_structure.isBullishStructure  = true;
            m_structure.isBearishStructure  = false;
            m_structure.isConsolidating     = false;
            m_structure.lastBreakType       = STRUCT_BREAK_CHOCH;
            m_structure.lastBreakWasCHoCH   = true;
            m_structure.lastBMSPrice        = close;
            m_structure.lastBreakPrice      = close;
            m_structure.lastChochTime       = TimeCurrent();
            m_structure.consecutiveBMS      = 1;
            return true;
        }
        if(m_structure.currentLow > 0.0 && close < m_structure.currentLow)
        {
            m_structure.isBearishStructure  = true;
            m_structure.isBullishStructure  = false;
            m_structure.isConsolidating     = false;
            m_structure.lastBreakType       = STRUCT_BREAK_CHOCH;
            m_structure.lastBreakWasCHoCH   = true;
            m_structure.lastBMSPrice        = close;
            m_structure.lastBreakPrice      = close;
            m_structure.lastChochTime       = TimeCurrent();
            m_structure.consecutiveBMS      = 1;
            return true;
        }
    }

    return false;
}

// A BMS counts as recent when its timestamp is at or after the open of bar maxBarsAgo
bool CMarketStructureAnalyzer::HasBMS(int maxBarsAgo)
{
    if(m_structure.lastBMSType == BMS_NONE)
        return false;
    
    datetime thresholdTime = iTime(m_symbol, m_timeframe, maxBarsAgo);
    return (m_structure.lastBMSTime >= thresholdTime);
}

bool CMarketStructureAnalyzer::HasMomentum()
{
    MqlRates rates[];
    ArraySetAsSeries(rates, true);
    if(CopyRates(m_symbol, m_timeframe, 0, 3, rates) != 3)
        return false;
    
    for(int i = 0; i < 2; i++)
    {
        double body = MathAbs(rates[i].close - rates[i].open);
        double range = rates[i].high - rates[i].low;
        
        if(range > 0 && body >= range * 0.70)
            return true;
    }
    
    if(rates[0].close > rates[1].close && rates[1].close > rates[2].close)
        return true;
    if(rates[0].close < rates[1].close && rates[1].close < rates[2].close)
        return true;
    
    return false;
}

bool CMarketStructureAnalyzer::HasVolume()
{
    long vol0 = iVolume(m_symbol, m_timeframe, 0);
    long vol1 = iVolume(m_symbol, m_timeframe, 1);
    long avgVol = 0;
    int validBars = 0;
    
    for(int i = 2; i < 22; i++)
    {
        long vol = iVolume(m_symbol, m_timeframe, i);
        if(vol > 0)
        {
            avgVol += vol;
            validBars++;
        }
    }
    if(validBars > 0)
        avgVol /= validBars;
    
    return (vol0 > avgVol * 1.5 || vol1 > avgVol * 1.5);
}

double CMarketStructureAnalyzer::GetATR(int period)
{
    int handle = m_atrHandle;
    // m_atrHandle is fixed at period 14; any other period needs a fresh manager handle
    if(period != 14 || handle == INVALID_HANDLE)
    {
        CIndicatorManager* indManager = CIndicatorManager::Instance();
        if(indManager != NULL)
            handle = indManager.GetATRHandle(m_symbol, m_timeframe, period);
    }
    
    if(handle == INVALID_HANDLE) return 0;
    
    double value[];
    ArraySetAsSeries(value, true);
    if(CopyBuffer(handle, 0, 0, 1, value) > 0)
    {
        return value[0];
    }
    
    return 0;
}

void CMarketStructureAnalyzer::UpdateMultiplexStructure()
{
    m_htf.timeframe = GetHigherTF(m_timeframe);
    m_mtf.timeframe = m_timeframe;
    m_ltf.timeframe = GetLowerTF(m_timeframe);
    
    AnalyzeStructure(m_htf);
    AnalyzeStructure(m_mtf);
    AnalyzeStructure(m_ltf);
}

ENUM_TIMEFRAMES CMarketStructureAnalyzer::GetHigherTF(ENUM_TIMEFRAMES tf)
{
    bool syntheticIndex = IsSyntheticIndexSymbolName(m_symbol);
    switch(tf)
    {
        case PERIOD_M1:  return syntheticIndex ? PERIOD_M5  : PERIOD_M15;
        case PERIOD_M5:  return syntheticIndex ? PERIOD_M15 : PERIOD_H1;
        case PERIOD_M15: return syntheticIndex ? PERIOD_H1  : PERIOD_H4;
        case PERIOD_M30: return syntheticIndex ? PERIOD_H1  : PERIOD_H4;
        case PERIOD_H1:  return syntheticIndex ? PERIOD_H4  : PERIOD_D1;
        case PERIOD_H4:  return PERIOD_D1;
        case PERIOD_D1:  return PERIOD_W1;
        default:         return PERIOD_D1;
    }
}

ENUM_TIMEFRAMES CMarketStructureAnalyzer::GetLowerTF(ENUM_TIMEFRAMES tf)
{
    bool syntheticIndex = IsSyntheticIndexSymbolName(m_symbol);
    switch(tf)
    {
        case PERIOD_W1:  return PERIOD_D1;
        case PERIOD_D1:  return PERIOD_H4;
        case PERIOD_H4:  return syntheticIndex ? PERIOD_M30 : PERIOD_H1;
        case PERIOD_H1:  return syntheticIndex ? PERIOD_M30 : PERIOD_M15;
        case PERIOD_M30: return syntheticIndex ? PERIOD_M15 : PERIOD_M5;
        case PERIOD_M15: return PERIOD_M5;
        case PERIOD_M5:  return PERIOD_M1;
        default:         return PERIOD_M5;
    }
}

void CMarketStructureAnalyzer::AnalyzeStructure(STFStructure &tfStruct)
{
    double high[], low[], close[];
    ArraySetAsSeries(high, true);
    ArraySetAsSeries(low, true);
    ArraySetAsSeries(close, true);
    
    if(CopyHigh(m_symbol, tfStruct.timeframe, 1, 50, high) <= 0) return;
    if(CopyLow(m_symbol, tfStruct.timeframe, 1, 50, low) <= 0) return;
    if(CopyClose(m_symbol, tfStruct.timeframe, 1, 50, close) <= 0) return;
    
    // Swing = beyond both neighbours one and two bars either side; only the first two count
    int swingHigh1 = -1, swingHigh2 = -1;
    int swingLow1 = -1, swingLow2 = -1;
    
    for(int i = 2; i < 48; i++)
    {
        if(high[i] > high[i-1] && high[i] > high[i+1] &&
           high[i] > high[i-2] && high[i] > high[i+2])
        {
            if(swingHigh1 == -1) swingHigh1 = i;
            else if(swingHigh2 == -1) { swingHigh2 = i; break; }
        }
    }
    
    for(int i = 2; i < 48; i++)
    {
        if(low[i] < low[i-1] && low[i] < low[i+1] &&
           low[i] < low[i-2] && low[i] < low[i+2])
        {
            if(swingLow1 == -1) swingLow1 = i;
            else if(swingLow2 == -1) { swingLow2 = i; break; }
        }
    }
    
    // Bullish needs a higher high AND a higher low; bearish the mirror image
    tfStruct.isBullish = false;
    tfStruct.isBearish = false;
    tfStruct.isConsolidating = true;
    
    if(swingHigh1 >= 0 && swingHigh2 >= 0 && swingLow1 >= 0 && swingLow2 >= 0)
    {
        bool higherHigh = (high[swingHigh1] > high[swingHigh2]);
        bool higherLow = (low[swingLow1] > low[swingLow2]);
        bool lowerHigh = (high[swingHigh1] < high[swingHigh2]);
        bool lowerLow = (low[swingLow1] < low[swingLow2]);
        
        if(higherHigh && higherLow)
        {
            tfStruct.isBullish = true;
            tfStruct.isConsolidating = false;
            tfStruct.strength = 0.8;
        }
        else if(lowerHigh && lowerLow)
        {
            tfStruct.isBearish = true;
            tfStruct.isConsolidating = false;
            tfStruct.strength = 0.8;
        }
    }
}



bool CMarketStructureAnalyzer::IsCISD(const ENUM_POSITION_TYPE direction, const int barShift)
{
    int totalBars = iBars(m_symbol, m_timeframe);
    if(totalBars <= barShift + 2)
        return false;

    double open0 = iOpen(m_symbol, m_timeframe, barShift);
    double close0 = iClose(m_symbol, m_timeframe, barShift);
    double high0 = iHigh(m_symbol, m_timeframe, barShift);
    double low0 = iLow(m_symbol, m_timeframe, barShift);

    double open1 = iOpen(m_symbol, m_timeframe, barShift + 1);
    double close1 = iClose(m_symbol, m_timeframe, barShift + 1);
    double high1 = iHigh(m_symbol, m_timeframe, barShift + 1);
    double low1 = iLow(m_symbol, m_timeframe, barShift + 1);

    double open2 = iOpen(m_symbol, m_timeframe, barShift + 2);
    double close2 = iClose(m_symbol, m_timeframe, barShift + 2);

    bool candle1Bullish = (close1 > open1);
    bool candle1Bearish = (close1 < open1);
    bool candle0Bullish = (close0 > open0);
    bool candle0Bearish = (close0 < open0);

    if(direction == POSITION_TYPE_BUY)
    {
        bool reclaimBody = (close0 > open1 && close0 > close1);
        bool deliveryShift = (high0 >= high1 || close0 > MathMax(open1, close1));
        bool priorPressure = candle1Bearish || close2 < open2;
        return (candle0Bullish && reclaimBody && deliveryShift && priorPressure);
    }

    if(direction == POSITION_TYPE_SELL)
    {
        bool reclaimBody = (close0 < open1 && close0 < close1);
        bool deliveryShift = (low0 <= low1 || close0 < MathMin(open1, close1));
        bool priorPressure = candle1Bullish || close2 > open2;
        return (candle0Bearish && reclaimBody && deliveryShift && priorPressure);
    }

    return false;
}

bool CMarketStructureAnalyzer::HasRecentBullishCISD(const int maxBarsAgo)
{
    int limit = MathMax(1, maxBarsAgo);
    for(int shift = 1; shift <= limit; shift++)
    {
        if(IsCISD(POSITION_TYPE_BUY, shift))
            return true;
    }
    return false;
}

bool CMarketStructureAnalyzer::HasRecentBearishCISD(const int maxBarsAgo)
{
    int limit = MathMax(1, maxBarsAgo);
    for(int shift = 1; shift <= limit; shift++)
    {
        if(IsCISD(POSITION_TYPE_SELL, shift))
            return true;
    }
    return false;
}




bool CMarketStructureAnalyzer::DetectFastCHOCH(bool &bullishBreak)
{
    // Closed bar only: the forming-bar close flip-flopped this bonus tick-by-tick
    // inside FVGScalper and AsianRangeBreak confidence scores.
    bullishBreak = false;
    double close1 = iClose(m_symbol, m_timeframe, 1);
    if(close1 <= 0) return false;

    double swingHigh = GetSwingHighLevel(20);
    if(swingHigh > 0 && close1 > swingHigh)
    {
        bullishBreak = true;
        return true;
    }

    double swingLow = GetSwingLowLevel(20);
    if(swingLow > 0 && close1 < swingLow)
        return true;

    return false;
}


// CISD displacement: the 5-bar close range must exceed 1.5 ATR
bool CMarketStructureAnalyzer::DetectCISDDisplacement()
{
    // Measured across closed bars (shifts 1 and 6): including the forming bar biased
    // displacement low for most of each bar's life.
    double close1 = iClose(m_symbol, m_timeframe, 1);
    double close6 = iClose(m_symbol, m_timeframe, 6);
    if(close1 <= 0 || close6 <= 0) return false;

    double displacement = MathAbs(close1 - close6);
    double atr = GetATR(14);
    if(atr <= 0) return false;

    return displacement > 1.5 * atr;
}

double CMarketStructureAnalyzer::GetSwingHighLevel(int lookback = 20)
{
    int highestBar = iHighest(m_symbol, m_timeframe, MODE_HIGH, lookback, 1);
    if(highestBar < 0) return 0.0;
    return iHigh(m_symbol, m_timeframe, highestBar);
}

double CMarketStructureAnalyzer::GetSwingLowLevel(int lookback = 20)
{
    int lowestBar = iLowest(m_symbol, m_timeframe, MODE_LOW, lookback, 1);
    if(lowestBar < 0) return 0.0;
    return iLow(m_symbol, m_timeframe, lowestBar);
}

#endif // __UICT_MARKET_STRUCTURE_ANALYZER_MQH__
