// Generates consensus signals per symbol
#property strict

#ifndef CORE_ORCHESTRATION_SIGNAL_GENERATOR_MQH
#define CORE_ORCHESTRATION_SIGNAL_GENERATOR_MQH

#include "../../Interfaces/IStrategy.mqh"
#include "../../Core/Management/EnterpriseStrategyManager.mqh"
#include "../../Core/Cache/ConsensusCache.mqh"
#include "../../Core/Utils/Enums.mqh"
#include "../../Core/Utils/JsonLogger.mqh"
#include "../../Core/Utils/IntentTrace.mqh"

class CSignalGenerator
{
private:
    CEnterpriseStrategyManager* m_managers[];
    string m_symbols[];
    int m_managerCount;
    CConsensusCache* m_consensusCache;

    int m_evalBudgetPerCycle;

    // Fair rotation index for the signal evaluation budget
    int m_evalStartIndex;

    // Last evaluated bar time per manager index (new-bar cadence gate)
    datetime m_lastEvalBar[];

    int m_dormancyStrikeBars;
    int m_dormancyCooldownMinutes;
    int m_dormantWarningCount[];
    datetime m_dormantCooldownUntil[];
    string m_dormantSymbols[];
    int m_dormantCount;

public:
    struct SSignalResult
    {
        ENUM_TRADE_SIGNAL signal;
        double confidence;
        int confluence;
        SConsensusDecisionContext decisionContext;
        bool valid;
        bool evaluated;
        string vetoReason;

        string intentId;
        
        SSignalResult() : signal(TRADE_SIGNAL_NONE), confidence(0), confluence(0),
                          valid(false), evaluated(false), vetoReason(""), intentId("") {}
    };

    CSignalGenerator() : m_managerCount(0), m_consensusCache(NULL),
                             m_evalBudgetPerCycle(8), m_dormantCount(0), m_evalStartIndex(0),
                             m_dormancyStrikeBars(3), m_dormancyCooldownMinutes(30)
        {
        }

    ~CSignalGenerator() {}

    // The scan budget is InpMaxSignalEvaluationsPerCycle; the dormancy park is the operator's, because a
    // 30-minute evaluation blackout is 30 bars of an M1 chart and half a bar of an H1 one.
    void SetScanPolicy(const int evalBudgetPerCycle, const int dormancyStrikeBars, const int dormancyCooldownMinutes)
    {
        if(evalBudgetPerCycle > 0)         m_evalBudgetPerCycle = evalBudgetPerCycle;
        if(dormancyStrikeBars > 0)         m_dormancyStrikeBars = dormancyStrikeBars;
        if(dormancyCooldownMinutes > 0)    m_dormancyCooldownMinutes = dormancyCooldownMinutes;
        PrintFormat("[SCAN-POLICY] evalBudget=%d per cycle | dormancy: %d no-signal bars -> %d min park",
                    m_evalBudgetPerCycle, m_dormancyStrikeBars, m_dormancyCooldownMinutes);
    }

    void Initialize(CEnterpriseStrategyManager* &managers[], string &symbols[], int count, CConsensusCache* cache)
    {
        m_managerCount = count;
        ArrayResize(m_managers, count);
        ArrayResize(m_symbols, count);
        for(int i = 0; i < count; i++)
        {
            m_managers[i] = managers[i];
            m_symbols[i] = symbols[i];
        }
        m_consensusCache = cache;
        ArrayResize(m_lastEvalBar, count);
        ArrayInitialize(m_lastEvalBar, 0);
        m_evalStartIndex = 0;
        Print("[SignalGenerator] Initialized with ", count, " symbol managers");
    }

                bool GenerateSignals(ENUM_SIGNAL_EVAL_MODE evalMode, SSignalResult &results[], const string corrId = "")
                {
                    ulong startTime = GetMicrosecondCount();
                    datetime now = TimeCurrent();

                // Periodic dormancy array compaction (every 60s)
                    static datetime s_lastDormantCompact = 0;
                    if(now - s_lastDormantCompact >= 60)
                    {
                        CompactDormantEntries();
                        s_lastDormantCompact = now;
                    }

                    // Single-threaded loop: the per-cycle eval budget below is the only throttle.

                ArrayResize(results, m_managerCount);
                for(int i = 0; i < m_managerCount; i++)
                    results[i] = SSignalResult();

                int signalsGenerated = 0;
                int evaluationsUsed = 0;

                // Only EVAL_MODE_NEW_BAR is ever passed on this path: EvaluateSymbol gates each symbol
                // to one evaluation per bar, so a between-bar (intrabar) consensus scan does not happen.
                int evalBudget = m_evalBudgetPerCycle;
                int selectedCount = 0;

                bool selected[];
                ArrayResize(selected, m_managerCount);
                ArrayInitialize(selected, false);

                SelectSymbolsForEval(evalMode, evalBudget, selected, selectedCount);

                for(int i = 0; i < m_managerCount && evaluationsUsed < evalBudget; i++)
                {
                    if(!selected[i]) continue;

                    CEnterpriseStrategyManager* manager = m_managers[i];
                    if(manager == NULL || IsInDormantCooldown(m_symbols[i]))
                        continue;

                    EvaluateSymbol(i, manager, evalMode, results, signalsGenerated, evaluationsUsed, corrId);
                }

                ulong elapsed = GetMicrosecondCount() - startTime;
                                        CJsonLogger::LogPerformance("SignalGenerator", "GenerateSignals_us", (double)elapsed, corrId);

                static datetime s_lastBudgetLog = 0;
                if(TimeCurrent() - s_lastBudgetLog >= 60)
                {
                    PrintFormat("[SCAN-BUDGET] mode=%s | evalBudget=%d | evaluations=%d | signalsGenerated=%d | dueSelected=%d",
                               (evalMode == EVAL_MODE_NEW_BAR) ? "NEW_BAR" : "INTRABAR",
                               evalBudget, evaluationsUsed, signalsGenerated, selectedCount);
                    s_lastBudgetLog = TimeCurrent();
                }

                return signalsGenerated > 0;
            }

    void SelectSymbolsForEval(ENUM_SIGNAL_EVAL_MODE evalMode, int budget, bool &selected[], int &selectedCount)
        {
            selectedCount = 0;
            if(m_managerCount <= 0 || budget <= 0)
            {
                m_evalStartIndex = 0;
                return;
            }

            ArrayResize(selected, m_managerCount);
            ArrayInitialize(selected, false);

            for(int i = 0; i < m_managerCount && selectedCount < budget; i++)
            {
                const int idx = (m_evalStartIndex + i) % m_managerCount;
                CEnterpriseStrategyManager* manager = m_managers[idx];
                if(manager == NULL || manager.GetStrategyCount() <= 0 ||
                   !manager.IsManagerInitialized() || IsInDormantCooldown(m_symbols[idx]))
                    continue;

                bool hasLiveVoter = false;
                const int strategyCount = manager.GetStrategyCount();
                for(int strategyIndex = 0; strategyIndex < strategyCount; strategyIndex++)
                {
                    if(manager.IsStrategyEnabled(strategyIndex) &&
                       manager.GetStrategyPtr(strategyIndex) != NULL &&
                       manager.IsStrategyLiveVotingEnabled(strategyIndex))
                    {
                        hasLiveVoter = true;
                        break;
                    }
                }
                if(!hasLiveVoter)
                    continue;

                ENUM_TIMEFRAMES timeframe = manager.GetEvaluationTimeframe();
                if(timeframe == PERIOD_CURRENT)
                    timeframe = manager.GetBaseTimeframe();

                const datetime barTime = iTime(m_symbols[idx], timeframe, 0);
                if(barTime <= 0)
                    continue;
                if(evalMode == EVAL_MODE_NEW_BAR && barTime == m_lastEvalBar[idx])
                    continue;

                selected[idx] = true;
                selectedCount++;
            }

            if(m_managerCount > 0)
                m_evalStartIndex = (m_evalStartIndex + 1) % m_managerCount;
        }

    void RecordDormancyWarning(const string symbol)
    {
        int idx = FindDormantIndex(symbol);
        if(idx < 0)
        {
            idx = m_dormantCount;
            ArrayResize(m_dormantSymbols, idx + 1);
            ArrayResize(m_dormantWarningCount, idx + 1);
            ArrayResize(m_dormantCooldownUntil, idx + 1);
            m_dormantSymbols[idx] = symbol;
            m_dormantWarningCount[idx] = 0;
            m_dormantCooldownUntil[idx] = 0;
            m_dormantCount++;
        }

        m_dormantWarningCount[idx]++;
        if(m_dormantWarningCount[idx] >= m_dormancyStrikeBars)
        {
            m_dormantCooldownUntil[idx] = TimeCurrent() + m_dormancyCooldownMinutes * 60;
            PrintFormat("[DORMANT-COOLDOWN] %s | %d consecutive no-signal cycles | cooling down %d min",
                        symbol, m_dormantWarningCount[idx], m_dormancyCooldownMinutes);
        }
    }

    void ClearDormancyWarning(const string symbol)
    {
        int idx = FindDormantIndex(symbol);
        if(idx >= 0)
        {
            m_dormantWarningCount[idx] = 0;
            m_dormantCooldownUntil[idx] = 0;
            // Remove entry entirely to prevent unbounded array growth
            RemoveDormantEntry(symbol);
        }
    }

    // Periodic compact: remove stale dormancy entries past cooldown
    void CompactDormantEntries()
    {
        datetime now = TimeCurrent();
        for(int i = m_dormantCount - 1; i >= 0; i--)
        {
            if(m_dormantCooldownUntil[i] > 0 && now > m_dormantCooldownUntil[i] + m_dormancyCooldownMinutes * 120)
            {
                RemoveDormantEntry(m_dormantSymbols[i]);
            }
        }
    }

    bool IsInDormantCooldown(const string symbol)
    {
        int idx = FindDormantIndex(symbol);
        if(idx < 0) return false;
        if(m_dormantCooldownUntil[idx] <= 0) return false;
        if(TimeCurrent() >= m_dormantCooldownUntil[idx])
        {
            // The strike count has to expire with the cooldown: RecordDormancyWarning tests >= and only a
            // signal clears it, so a symbol that comes out of cooldown quiet re-armed 30 more minutes on its
            // first no-signal bar and was effectively never evaluated again.
            m_dormantCooldownUntil[idx] = 0;
            m_dormantWarningCount[idx] = 0;
            PrintFormat("[DORMANT-COOLDOWN] %s | cooldown expired, strikes reset | evaluating again", symbol);
            return false;
        }
        return true;
    }

    int FindDormantIndex(const string symbol)
    {
        for(int i = 0; i < m_dormantCount; i++)
            if(m_dormantSymbols[i] == symbol) return i;
        return -1;
    }

    void RemoveDormantEntry(const string symbol)
    {
        int idx = FindDormantIndex(symbol);
        if(idx < 0) return;

        for(int i = idx; i < m_dormantCount - 1; i++)
        {
            m_dormantSymbols[i] = m_dormantSymbols[i + 1];
            m_dormantWarningCount[i] = m_dormantWarningCount[i + 1];
            m_dormantCooldownUntil[i] = m_dormantCooldownUntil[i + 1];
        }

        m_dormantCount--;
        if(m_dormantCount > 0)
        {
            ArrayResize(m_dormantSymbols, m_dormantCount);
            ArrayResize(m_dormantWarningCount, m_dormantCount);
            ArrayResize(m_dormantCooldownUntil, m_dormantCount);
        }
        else
        {
            ArrayFree(m_dormantSymbols);
            ArrayFree(m_dormantWarningCount);
            ArrayFree(m_dormantCooldownUntil);
        }

        PrintFormat("[DORMANT-REMOVED] %s | entry removed from tracking", symbol);
    }

        int FindManagerIndex(const string symbol) const
        {
            for(int i = 0; i < m_managerCount; i++)
            {
                if(m_symbols[i] == symbol)
                    return i;
            }
            return -1;
        }

        // Results go into results[managerIdx] so the consumer's index-by-manager pairing stays
        // correct; signalsGenerated only counts non-empty slots.
        void EvaluateSymbol(const int managerIdx, CEnterpriseStrategyManager* manager, ENUM_SIGNAL_EVAL_MODE evalMode, SSignalResult &results[], int &signalsGenerated, int &evaluationsUsed, const string corrId = "")
        {
            if(managerIdx < 0 || managerIdx >= ArraySize(m_symbols) ||
               managerIdx >= ArraySize(results) || manager == NULL)
                return;

            const string symbol = m_symbols[managerIdx];

            ENUM_TIMEFRAMES timeframe = manager.GetEvaluationTimeframe();
            if(timeframe == PERIOD_CURRENT)
                timeframe = manager.GetBaseTimeframe();

            datetime decisionBarTime = iTime(symbol, timeframe, 0);
            if(evalMode == EVAL_MODE_NEW_BAR &&
               (decisionBarTime <= 0 || decisionBarTime == m_lastEvalBar[managerIdx]))
                return;

            evaluationsUsed++;
            string intentId = CIntentTrace::BuildId(symbol, decisionBarTime, timeframe, evalMode);

            double confidence = 0.0;
            int confluence = 0;

            ENUM_TRADE_SIGNAL signal = manager.GetConsensusSignalForSymbolWithConfluenceMode(
                symbol, confidence, confluence, evalMode, intentId);

            if(evalMode == EVAL_MODE_NEW_BAR)
                m_lastEvalBar[managerIdx] = decisionBarTime;

            results[managerIdx].evaluated = true;
            if(signal == TRADE_SIGNAL_NONE)
            {
                results[managerIdx].vetoReason = "no_actionable_consensus";
                CIntentTrace::LogStage(intentId, symbol, "CONSENSUS", "REJECT", "no_actionable_consensus");
                return;
            }

            ClearDormancyWarning(symbol);

            SConsensusDecisionContext ctx;
            manager.GetLastDecisionContext(ctx);

            // Validation is performed in EAOrchestrator using EnterpriseStrategyManager's ValidateSignal()
            results[managerIdx].signal = signal;
            results[managerIdx].confidence = confidence;
            results[managerIdx].confluence = confluence;
            results[managerIdx].decisionContext = ctx;
            results[managerIdx].valid = true;
            results[managerIdx].vetoReason = "";
            results[managerIdx].intentId = intentId;
            signalsGenerated++;
        }

    };

#endif // CORE_ORCHESTRATION_SIGNAL_GENERATOR_MQH
