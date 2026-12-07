// NeuralNetRegistry.mqh
// Consolidates Neural Network strategies and AI adapters
#property strict

#ifndef CORE_REGISTRY_NEURAL_NET_REGISTRY_MQH
#define CORE_REGISTRY_NEURAL_NET_REGISTRY_MQH

#include "../../AIModules/NeuralNetworkStrategy.mqh"
#include "../../Core/Strategy/AIStrategyAdapter.mqh"
#include "../Position/PositionManager.mqh"
#include "../../Core/Trading/TradeAttributionManager.mqh"

class CNeuralNetRegistry
{
private:
    struct SNNEntry
    {
        string                    symbol;
        CNeuralNetworkStrategy*   neuralNet;
        CAIStrategyAdapter*       aiAdapter;
        ENUM_TIMEFRAMES           timeframe;
        bool                      active;

        SNNEntry() : symbol(""), neuralNet(NULL), aiAdapter(NULL), timeframe(PERIOD_CURRENT), active(false) {}

        ~SNNEntry()
        {
            if(CheckPointer(neuralNet) == POINTER_DYNAMIC) { delete neuralNet; neuralNet = NULL; }
            if(CheckPointer(aiAdapter) == POINTER_DYNAMIC) { delete aiAdapter; aiAdapter = NULL; }
        }
    };

    SNNEntry m_entries[];
    int m_entryCount;

    int GetIndex(const string symbol, bool createIfMissing = true)
    {
        for(int i = 0; i < m_entryCount; i++)
            if(m_entries[i].symbol == symbol) return i;

        if(!createIfMissing) return -1;

        int idx = m_entryCount;
        ArrayResize(m_entries, idx + 1);
        m_entries[idx].symbol = symbol;
        m_entryCount++;
        return idx;
    }

public:
    CNeuralNetRegistry() : m_entryCount(0) { ArrayResize(m_entries, 0); }
    ~CNeuralNetRegistry() { Clear(); }

    void Clear()
    {
        ArrayResize(m_entries, 0);
        m_entryCount = 0;
    }

    int Count() const { return m_entryCount; }

    CNeuralNetworkStrategy* GetNeuralNet(const string symbol)
    {
        int idx = GetIndex(symbol, false);
        return (idx >= 0) ? m_entries[idx].neuralNet : NULL;
    }

    CAIStrategyAdapter* GetAIAdapter(const string symbol)
    {
        int idx = GetIndex(symbol, false);
        return (idx >= 0) ? m_entries[idx].aiAdapter : NULL;
    }

    void ReleaseSymbol(const string symbol)
    {
        int idx = GetIndex(symbol, false);
        if(idx >= 0)
        {
            // Destructors handle cleanup
            for(int i = idx; i < m_entryCount - 1; i++)
                m_entries[i] = m_entries[i + 1];
            ArrayResize(m_entries, m_entryCount - 1);
            m_entryCount--;
        }
    }

    void OnDeinitAll()
    {
        // Destructors handle cleanup automatically when Clear() is called
        // CNeuralNetworkStrategy destructor saves checkpoint
    }

    // Drive online learning (ResolveBarriers + self-labeled observations) for every active network.
    // Historically this was a commented-out `m_nnRegistry.TickOnlineLearningAll()` call in the
    // orchestrator (the method did not exist and the loop was never invoked), so the Neural Net
    // never collected training data: 0 training steps, perpetual cold-start, 100% abstain votes.
    // The method now exists and is invoked from EAOrchestrator::ProcessAISubsystems.
    void TickOnlineLearningAll()
    {
        for(int i = 0; i < m_entryCount; i++)
        {
            if(m_entries[i].active && m_entries[i].neuralNet != NULL)
                m_entries[i].neuralNet.TickOnlineLearning();
        }
    }
};

#endif // CORE_REGISTRY_NEURAL_NET_REGISTRY_MQH