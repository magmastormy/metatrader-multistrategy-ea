// Revised entry rules, one switch per strategy. Each stays off until it beats the old rule on fresh
// windows, so old and new can be compared with one build. PopulateSharedOrchestratorConfig() copies the
// matching inputs here once at init; a global that is never assigned reads false (old behaviour).
#ifndef STRATEGY_RULE_FLAGS_MQH
#define STRATEGY_RULE_FLAGS_MQH

struct SStrategyRuleFlags
{
    bool orbFirstBreakOnly;       // Opening Range Breakout: one signal per direction per day
    bool turtleOneShotSweep;      // Turtle Soup: one signal per sweep bar, void once price closes back through
    bool srWithTrendOncePerBar;   // Support/Resistance: bounces only with the EMA50/200 trend, one signal per bar
    bool breakerFirstRetestOnly;  // Breaker Block: one signal per breaker zone
    bool liqSweepInsideOpen;      // Liquidity Sweep: the sweep bar must open on the inside of the level
    bool compressionRevised;      // Range Compression: reset stale squeeze count; gate as a breakout, not a fade
    bool candleThreeBarOnly;      // Candlestick: three-bar patterns only (stars, soldiers/crows)
};

SStrategyRuleFlags g_strategyRules;

#endif // STRATEGY_RULE_FLAGS_MQH
