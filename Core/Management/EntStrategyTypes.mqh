// Shared value types and file-scope enum -> text / clamp helpers for the manager slice modules.
// They must be visible before CStrategyStateReporter / CStrategyRegistryState /
// CConsensusEngine define, so keep this include where the originals sat: after the registry, before them.
#ifndef ENT_STRATEGY_TYPES_MQH
#define ENT_STRATEGY_TYPES_MQH

#include "../Utils/Enums.mqh"              // ENUM_STRATEGY_TIER / ROLE / CLUSTER / TRADE_SIGNAL
#include "../../Interfaces/IStrategy.mqh"  // IStrategy* member of StrategyEntry

struct StrategyEntry
{
    IStrategy* strategy;
    string name;
    bool enabled;
    bool liveVotingEnabled;
    int role;
    int cluster;
    ENUM_STRATEGY_TIER tier;             // Strategy Tier (Ranking Matrix)
    double weight;
    ENUM_TIMEFRAMES timeframe;
    int successCount;
    int failCount;
    double healthScore;
    double participationScore;
    ENUM_TRADE_SIGNAL lastSignal;
    double lastSignalConfidence;
    datetime lastEvaluationTime;

    int totalTrades;
    int winningTrades;
    double avgProfit;

    int consecutiveLosses;
    int consecutiveWins;

};

string StrategyRoleToString(const ENUM_STRATEGY_ROLE role)
{
    switch(role)
    {
        case PRIMARY_ALPHA: return "PRIMARY_ALPHA";
        case CONTEXT_FEATURE: return "CONTEXT_FEATURE";
        default: return "PRIMARY_ALPHA";
    }
}

string StrategyClusterToString(const ENUM_STRATEGY_CLUSTER cluster)
{
    switch(cluster)
    {
        case TREND_CLUSTER: return "TREND_CLUSTER";
        case MEAN_REVERSION_CLUSTER: return "MEAN_REVERSION_CLUSTER";
        case STRUCTURE_CLUSTER: return "STRUCTURE_CLUSTER";
        case SCALP_CLUSTER: return "SCALP_CLUSTER";
        case STRATEGY_CLUSTER_NONE:
        default:
            return "NONE";
    }
}

string TradeSignalToString(const ENUM_TRADE_SIGNAL signal)
{
    switch(signal)
    {
        case TRADE_SIGNAL_BUY: return "BUY";
        case TRADE_SIGNAL_SELL: return "SELL";
        case TRADE_SIGNAL_NONE: return "NONE";
        default: return "UNKNOWN";
    }
}

#endif // ENT_STRATEGY_TYPES_MQH
