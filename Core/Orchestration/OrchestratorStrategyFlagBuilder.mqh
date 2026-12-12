// Builds the global and per-symbol indicator-strategy enable flag vectors.
// All methods are static - this cluster owns no state; config and the multi-asset
// profiler arrive as parameters.
#property strict

#ifndef CORE_ORCHESTRATION_ORCHESTRATOR_STRATEGY_FLAG_BUILDER_MQH
#define CORE_ORCHESTRATION_ORCHESTRATOR_STRATEGY_FLAG_BUILDER_MQH

#include "OrchestratorConfig.mqh"
#include "OrchestratorSymbolClassifier.mqh"
#include "../Strategy/StrategyCatalog.mqh"

// Mirrored from EAOrchestrator.mqh; #ifndef-guarded so the value stays single-sourced.
#ifndef STRATEGY_COUNT
#define STRATEGY_COUNT 32
#endif

class COrchestratorStrategyFlagBuilder
{
public:
    // The operator's enable input for one flag slot. A slot with no case here has no input, and the
    // caller prints which row that leaves switched off.
    static bool ConfigEnableForSlot(const SOrchestratorConfig &config, const int si, bool &hasInput)
    {
        hasInput = true;
        switch(si)
        {
            case SI_MOMENTUM:               return config.enableMomentum;
            case SI_TREND:                  return config.enableTrend;
            case SI_SUPPORT_RESISTANCE:     return config.enableSupportResistance;
            case SI_CANDLESTICK:            return config.enableCandlestick;
            case SI_MEAN_REVERSION:         return config.enableMeanReversion;
            case SI_VOLATILITY_BREAKOUT:    return config.enableVolatilityBreakout;
            case SI_STATISTICAL_ARBITRAGE:  return config.enableStatisticalArbitrage;
            case SI_FVG_SCALPER:            return config.enableFVGScalper;
            case SI_TURTLE_SOUP:            return config.enableTurtleSoup;
            case SI_BREAKER_BLOCK:          return config.enableBreakerBlock;
            case SI_NY_OPEN_GAP:            return config.enableNYOpenGap;
            case SI_ASIAN_RANGE_BREAK:      return config.enableAsianRangeBreak;
            case SI_LIQUIDITY_SWEEP:        return config.enableLiquiditySweep;
            case SI_RANGE_COMPRESSION:      return config.enableRangeCompression;
            case SI_DONCHIAN_BREAKOUT:      return config.enableDonchianBreakout;
            case SI_RSI2_PULLBACK:          return config.enableRSI2Pullback;
            case SI_DAILY_LEVEL_BREAKOUT:   return config.enableDailyLevelBreakout;
            case SI_DAILY_LEVEL_FADE:       return config.enableDailyLevelFade;
            case SI_EMA_RIBBON:             return config.enableEMARibbon;
            case SI_GAP_CONTINUATION:       return config.enableGapContinuation;
            case SI_OPENING_RANGE_BREAKOUT: return config.enableOpeningRangeBreakout;
            case SI_ICT_SESSION_GAP:        return config.enableICTSessionGap;
            case SI_ICT_STRUCTURE_SHIFT:    return config.enableICTStructureShift;
            case SI_VOLATILITY_TREND_PULLBACK: return config.enableVolatilityTrendPullback;
        }
        hasInput = false;
        return false;
    }

    static bool BuildStrategyFlags(const SOrchestratorConfig &config, bool &flags[])
    {
        ArrayResize(flags, STRATEGY_COUNT);
        ArrayInitialize(flags, false);

        BuildStrategyCatalog();
        for(int i = 0; i < g_strategyCatalogCount; i++)
        {
            if(g_strategyCatalog[i].kind != CAT_KIND_INDICATOR)
                continue;
            const int si = CatalogEnableSlot(i);
            if(si < 0 || si >= STRATEGY_COUNT)
                continue;

            bool hasInput = false;
            const bool on = ConfigEnableForSlot(config, si, hasInput);
            if(!hasInput)
            {
                PrintFormat("[CATALOG] %s | enable slot %d has no operator input - it stays off unless curated",
                            g_strategyCatalog[i].name, si);
                continue;
            }
            flags[si] = on;
            // Curated mode force-enables the rows marked curatedEnable, but only when the operator has not
            // explicitly switched the row off. An explicit false enableX input always wins over curated.
            if(config.useCuratedStrategySet && CatalogCuratedEnable(i) && on) flags[si] = true;
        }

        return true;
    }

    static bool BuildStrategyFlagsForSymbol(const SOrchestratorConfig &config,
                                            CMultiAssetProfiler *multiAssetProfiler,
                                            const string &symbol,
                                            const bool &globalFlags[],
                                            bool &symbolFlags[])
    {
        ArrayResize(symbolFlags, ArraySize(globalFlags));
        ArrayCopy(symbolFlags, globalFlags);

        bool isSynthetic = COrchestratorSymbolClassifier::IsSyntheticIndexSymbolName(symbol);

        if(config.useSymbolClassProfiles)
        {
            if(isSynthetic)
            {
                // Per-family enablement flags come from DerivAssetProfiler.
                CDerivAssetProfiler* derivProfiler = (multiAssetProfiler != NULL)
                                                     ? multiAssetProfiler.GetDerivProfiler()
                                                     : NULL;
                if(derivProfiler != NULL)
                {
                    SDerivProfile profile = derivProfiler.GetProfile(symbol);

                    if(!profile.enableTrendStrategies)
                    {
                        symbolFlags[SI_TREND] = false;
                    }
                    if(!profile.enableMomentumStrategies)
                    {
                        symbolFlags[SI_MOMENTUM] = false;
                    }

                    // No print here: this builder runs once per scan per symbol, and the family/flags it
                    // reports are static for the symbol. The same information is printed once at init
                    // ([DERIV-PROFILER] family=... ->... enabled) and per symbol by [WIRE-STATUS];
                    // repeating it every scan was pure journal I/O, not telemetry.
                }
                else
                {
                    // Fallback when the profiler is unavailable: static synthetic roster below.
                    symbolFlags[SI_MOMENTUM] = false;
                    symbolFlags[SI_TREND] = false;
                    symbolFlags[SI_MEAN_REVERSION] = true;
                    symbolFlags[SI_VOLATILITY_BREAKOUT] = true;
                    symbolFlags[SI_FVG_SCALPER] = true;
                }
            }
            else
            {
                // Non-synthetic symbols: trend and momentum are always enabled.
                symbolFlags[SI_TREND] = true;
                symbolFlags[SI_MOMENTUM] = true;
            }
        }

        // Forex allowlist (default off): measured per strategy over 3 windows, only Asian Range Break was
        // positive on EURUSD/GBPUSD/USDJPY in every window while the other 19 summed negative there. When
        // the operator sets InpForexStrategyAllowlist, forex pairs vote with those strategies only. An
        // empty or fully unparseable list leaves the roster unchanged (never silently empties it).
        if(config.forexStrategyAllowlist != "" && !isSynthetic && COrchestratorSymbolClassifier::IsForexSymbol(symbol))
        {
            string parts[];
            const int n = StringSplit(config.forexStrategyAllowlist, ',', parts);
            bool allowed[];
            ArrayResize(allowed, ArraySize(symbolFlags));
            ArrayInitialize(allowed, false);
            int valid = 0;
            for(int p = 0; p < n; p++)
            {
                string token = parts[p];
                StringTrimLeft(token);
                StringTrimRight(token);
                const int si = (int)StringToInteger(token);
                if(token == "" || si < 0 || si >= ArraySize(allowed) || (si == 0 && token != "0"))
                    continue;
                allowed[si] = true;
                valid++;
            }
            static string reported = "|";
            if(valid == 0)
            {
                if(StringFind(reported, "|bad|") < 0)
                {
                    reported += "bad|";
                    PrintFormat("[FOREX-ALLOWLIST] ignored: '%s' has no valid strategy index; forex roster unchanged",
                                config.forexStrategyAllowlist);
                }
            }
            else
            {
                for(int si = 0; si < ArraySize(symbolFlags); si++)
                    if(!allowed[si]) symbolFlags[si] = false;
                if(StringFind(reported, "|" + symbol + "|") < 0)
                {
                    reported += symbol + "|";
                    PrintFormat("[FOREX-ALLOWLIST] %s votes with strategy indices [%s] only", symbol, config.forexStrategyAllowlist);
                }
            }
        }

        // Single-strategy mode: only the selected strategy runs at will. Overrides every other
        // enable path (global input, curated force-enable, symbol-class profiling) so the operator
        // can isolate exactly one strategy for testing or live use.
        if(config.singleStrategy != SI_NONE && config.singleStrategy >= 0 && config.singleStrategy < STRATEGY_COUNT)
        {
            for(int si = 0; si < STRATEGY_COUNT; si++)
                if(si != config.singleStrategy) symbolFlags[si] = false;
        }

        return true;
    }
};

#endif // CORE_ORCHESTRATION_ORCHESTRATOR_STRATEGY_FLAG_BUILDER_MQH
