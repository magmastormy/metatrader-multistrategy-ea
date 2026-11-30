// Writes through the manager's narrow per-field accessors via a NON-const back-pointer.
// Include only from EnterpriseStrategyManager.mqh; it is not usable standalone.
#ifndef STRATEGY_LIFECYCLE_MQH
#define STRATEGY_LIFECYCLE_MQH

#include "../Utils/Enums.mqh"                          // ENUM_TRADE_SIGNAL, ENUM_TIMEFRAMES
#include "../../Interfaces/IStrategy.mqh"              // IStrategy::SetEnabled / ShouldDisableModel / OnNewBar
#include "../Engines/FourStateRegimeDetector.mqh"      // CFourStateRegimeDetector
#include "../Visualization/ChartDrawingManager.mqh"    // CChartDrawingManager

class CEnterpriseStrategyManager;   // forward: held as a mutable pointer

// Lifecycle facade over CEnterpriseStrategyManager
class CStrategyLifecycle
{
private:
    CEnterpriseStrategyManager* m_src;

public:
    CStrategyLifecycle() : m_src(NULL) {}

    void SetSource(CEnterpriseStrategyManager* src) { m_src = src; }

    void PrepareNewBar(const string symbol, ENUM_TIMEFRAMES timeframe);
    void OnNewBar(const string symbol, ENUM_TIMEFRAMES timeframe, const int strategyIndex = -1);
};

// Shared maintenance runs once before one or more scoped strategy callbacks.
void CStrategyLifecycle::PrepareNewBar(const string symbol, ENUM_TIMEFRAMES timeframe)
{
    if(m_src == NULL)
        return;

    CChartDrawingManager* drawingManager = m_src.GetDrawingManager();
    if(drawingManager != NULL)
        drawingManager.CleanupOldObjects();

    // barTime is unused downstream, but iTime() triggers history loading as a side effect.
    datetime barTime = iTime(symbol, timeframe, 0);
    if(barTime <= 0)
        barTime = TimeCurrent();

    CFourStateRegimeDetector* regimeDetector = m_src.GetFourStateRegimeDetectorConst();
    if(regimeDetector != NULL && m_src.IsRegimeDetectorInitialized())
    {
        regimeDetector.Update();
    }
}

// Must be called from main EA on each new bar
void CStrategyLifecycle::OnNewBar(const string symbol, ENUM_TIMEFRAMES timeframe, const int strategyIndex)
{
    if(m_src == NULL)
        return;

    const int strategyCount = m_src.GetStrategyCount();
    if(!m_src.IsManagerInitialized() || strategyCount == 0)
        return;

    if(strategyIndex >= 0)
    {
        IStrategy* strategy = m_src.GetStrategyPtr(strategyIndex);
        if(strategy == NULL)
            return;
        ENUM_TIMEFRAMES strategyTimeframe = m_src.GetStrategyTimeframe(strategyIndex);
        if(strategyTimeframe == PERIOD_CURRENT)
            strategyTimeframe = timeframe;
        strategy.OnNewBar(symbol, strategyTimeframe);
        return;
    }

    PrepareNewBar(symbol, timeframe);

    for(int i = 0; i < strategyCount; i++)
    {
        IStrategy* strategy = m_src.GetStrategyPtr(i);
        if(strategy == NULL)
            continue;

        if(m_src.IsStrategyEnabled(i))
        {
            ENUM_TIMEFRAMES strategyTimeframe = m_src.GetStrategyTimeframe(i);
            if(strategyTimeframe == PERIOD_CURRENT)
                strategyTimeframe = timeframe;
            strategy.OnNewBar(symbol, strategyTimeframe);
        }
        else
        {
            m_src.SetStrategyLastSignal(i, TRADE_SIGNAL_NONE);
            m_src.SetStrategyLastSignalConfidence(i, 0.0);
        }
    }
}

#endif // STRATEGY_LIFECYCLE_MQH
