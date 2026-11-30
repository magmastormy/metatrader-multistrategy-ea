// Builds trade candidates from validated signals
#property strict

#ifndef CORE_ORCHESTRATION_CANDIDATE_BUILDER_MQH
#define CORE_ORCHESTRATION_CANDIDATE_BUILDER_MQH

#include "../../Core/Management/EnterpriseStrategyManager.mqh"
#include "../../Core/Risk/UnifiedRiskManager.mqh"
#include "../../Core/Risk/PositionSizer.mqh"
#include "../Risk/RiskTierManager.mqh"
#include "../Risk/CompoundingTierManager.mqh"
#include "../../Core/Engines/FamilyStrategyWeightMatrix.mqh"
#include "../../Core/Engines/SessionWeightManager.mqh"
#include "../../Core/Engines/SkewStepAnalyzer.mqh"
#include "../../Core/Utils/Enums.mqh"
#include "../../Core/AI/VolatilityRegimeModel.mqh"   // Batch 278: sizes risk from predicted volatility regime
#include "../../Core/Utils/JsonLogger.mqh"
#include "../../Core/Utils/Instruments.mqh"

struct STradeCandidate
{
    string symbol;
    string intentId;
    string failureReason;
    ENUM_ORDER_TYPE orderType;
    double entryPrice;
    double stopLossPips;
    double takeProfitPips;
    double lotSize;
    double riskPercent;
    double confidence;
    int confluence;  // Added for authority resolution
    string strategy;
    string reasoning;
    string strategyRole;
    string strategyCluster;
    string contributorSummary;
    string clusterCode;
    string virtualReservationOwnerTag;
    datetime requestTime;
    double qualityScore;
    double convictionScore;
    double readinessScore;
    double contextScore;
    double costScore;
    string liveAuthorityReason;
    bool hasAIContributor;
    bool hasONNXContributor;
    bool hasNeuralNetContributor;
    bool hasIndicatorContributor;
    int indicatorContributorCount;
    string predictionId;  // For linking trade outcome to NN training (L11-014)
    
    STradeCandidate() : symbol(""), intentId(""), failureReason(""), orderType(ORDER_TYPE_BUY), entryPrice(0), stopLossPips(0),
                       takeProfitPips(0), lotSize(0), riskPercent(0), confidence(0),
                       confluence(0), virtualReservationOwnerTag(""),
                       qualityScore(0), convictionScore(0), readinessScore(0), contextScore(0),
                       costScore(0),
                       hasAIContributor(false), hasONNXContributor(false),
                       hasNeuralNetContributor(false),
                       hasIndicatorContributor(false), indicatorContributorCount(0),
                       predictionId("") {}
};

class CCandidateBuilder
{
private:
    CUnifiedRiskManager*        m_riskManager;
    CPositionSizer*             m_positionSizer;
    CTradeManager*              m_tradeManager;
    CPerformanceAnalytics*      m_performanceAnalytics;
    CDerivAssetProfiler*        m_derivProfiler;
    
    // Stored from Initialize(); no method in this class reads any of these five.
    CRiskTierManager*           m_riskTierManager;
    CCompoundingTierManager*    m_compoundingTierManager;
    CFamilyStrategyWeightMatrix* m_familyWeightMatrix;
    CSessionWeightManager*      m_sessionWeightManager;
    CSkewStepAnalyzer*          m_skewStepAnalyzer;
    
    double                      m_minRRDefault;
    double                      m_minRRMeanReversion;
    double                      m_maxSpreadToTpRatio;
    double                      m_aiDrawdownSizingLimit;
    bool                        m_antiMartingaleEnabled;
    int                         m_maxPositionsPerSymbol;

    // Stop-geometry experiment switches. All zero = the shipped resolver, byte for byte.
    int                         m_stopAtrTimeframe;
    double                      m_swingSnapAtrMin;
    double                      m_swingSnapAtrMax;
    double                      m_swingSnapBufferPips;
    int                         m_swingSnapLookbackBars;
    
    double                      m_minRRByCluster[];
    
        int                         m_hybridGateRelaxAfterCycles;
        double                      m_aiStandaloneMinConfidence;
        double                      m_aiStandaloneRelaxedConfidence;
        string                      m_symbolCyclesSinceIndicator[];
        int                         m_symbolCyclesSinceIndicatorValues[];
        int                         m_symbolCycleCount;
        string                      m_symbolHybridGateRelaxedKeys[];
        bool                        m_symbolHybridGateRelaxedValues[];
        int                         m_symbolHybridGateRelaxedCount;
    
    bool ContributorsIncludeIndicator(const string &contributors[])
    {
        for(int i = 0; i < ArraySize(contributors); i++)
            if(CatalogContributorIsIndicator(contributors[i]))
                return true;
        return false;
    }
    
    int CountIndicatorContributors(const string &contributors[])
    {
        int count = 0;
        for(int i = 0; i < ArraySize(contributors); i++)
            if(CatalogContributorIsIndicator(contributors[i]))
                count++;
        return count;
    }

    int GetCyclesSinceIndicatorSignal(const string &symbol)
    {
        for(int i = 0; i < m_symbolCycleCount; i++)
        {
            if(m_symbolCyclesSinceIndicator[i] == symbol)
                return m_symbolCyclesSinceIndicatorValues[i];
        }
        return 0; // Not found, return 0
    }

    void SetCyclesSinceIndicatorSignal(const string &symbol, int cycles)
    {
        for(int i = 0; i < m_symbolCycleCount; i++)
        {
            if(m_symbolCyclesSinceIndicator[i] == symbol)
            {
                m_symbolCyclesSinceIndicatorValues[i] = cycles;
                return;
            }
        }
        if(m_symbolCycleCount < ArraySize(m_symbolCyclesSinceIndicator))
        {
            m_symbolCyclesSinceIndicator[m_symbolCycleCount] = symbol;
            m_symbolCyclesSinceIndicatorValues[m_symbolCycleCount] = cycles;
            m_symbolCycleCount++;
        }
    }

    void IncrementCyclesSinceIndicatorSignal(const string &symbol)
    {
        int currentCycles = GetCyclesSinceIndicatorSignal(symbol);
        SetCyclesSinceIndicatorSignal(symbol, currentCycles + 1);
    }

    bool GetHybridGateRelaxed(const string &symbol)
    {
        for(int i = 0; i < m_symbolHybridGateRelaxedCount; i++)
        {
            if(m_symbolHybridGateRelaxedKeys[i] == symbol)
                return m_symbolHybridGateRelaxedValues[i];
        }
        return false; // Not found, default to false
    }

    void SetHybridGateRelaxed(const string &symbol, bool relaxed)
    {
        for(int i = 0; i < m_symbolHybridGateRelaxedCount; i++)
        {
            if(m_symbolHybridGateRelaxedKeys[i] == symbol)
            {
                m_symbolHybridGateRelaxedValues[i] = relaxed;
                return;
            }
        }
        if(m_symbolHybridGateRelaxedCount < ArraySize(m_symbolHybridGateRelaxedKeys))
        {
            m_symbolHybridGateRelaxedKeys[m_symbolHybridGateRelaxedCount] = symbol;
            m_symbolHybridGateRelaxedValues[m_symbolHybridGateRelaxedCount] = relaxed;
            m_symbolHybridGateRelaxedCount++;
        }
    }

    // Symbols the live-authority ladder sizes under SYMBOL_VOLUME_MIN, counted per symbol for the refusal line.
    string m_authorityBlockSymbols[];
    int    m_authorityBlockCounts[];
    int    m_authorityBlockedTotal;
    // Count kept separately: ArraySize() binds its argument by reference, so a const method cannot read it.
    int    m_authorityBlockSymbolsCount;

    int NoteAuthorityBlock(const string symbol)
    {
        for(int i = 0; i < m_authorityBlockSymbolsCount; i++)
        {
            if(m_authorityBlockSymbols[i] == symbol)
            {
                m_authorityBlockCounts[i]++;
                return m_authorityBlockCounts[i];
            }
        }
        int n = m_authorityBlockSymbolsCount;
        ArrayResize(m_authorityBlockSymbols, n + 1);
        ArrayResize(m_authorityBlockCounts, n + 1);
        m_authorityBlockSymbols[n] = symbol;
        m_authorityBlockCounts[n] = 1;
        m_authorityBlockSymbolsCount = n + 1;
        return 1;
    }

    void ReleaseCandidateReservation(STradeCandidate &candidate)
    {
        if(candidate.virtualReservationOwnerTag == "" || m_riskManager == NULL)
            return;
        m_riskManager.ReleaseVirtualPosition(candidate.virtualReservationOwnerTag);
        candidate.virtualReservationOwnerTag = "";
    }

    bool RejectCandidate(STradeCandidate &candidate, const string reason)
    {
        candidate.failureReason = reason;
        return false;
    }

public:
    CCandidateBuilder() : 
            m_riskManager(NULL), m_positionSizer(NULL), m_tradeManager(NULL),
            m_performanceAnalytics(NULL), m_derivProfiler(NULL),
            m_minRRDefault(2.0), m_minRRMeanReversion(1.5),
            m_maxSpreadToTpRatio(0.15),
            m_aiDrawdownSizingLimit(0.2), m_antiMartingaleEnabled(true),
            m_maxPositionsPerSymbol(0),
            m_stopAtrTimeframe(0), m_swingSnapAtrMin(0.0), m_swingSnapAtrMax(0.0),
            m_swingSnapBufferPips(5.0), m_swingSnapLookbackBars(15),
            m_hybridGateRelaxAfterCycles(5), m_aiStandaloneMinConfidence(0.65),
                m_aiStandaloneRelaxedConfidence(0.65), m_symbolCycleCount(0),
                m_symbolHybridGateRelaxedCount(0),
                m_riskTierManager(NULL), m_compoundingTierManager(NULL),
                m_familyWeightMatrix(NULL), m_sessionWeightManager(NULL),
                m_skewStepAnalyzer(NULL), m_authorityBlockedTotal(0), m_authorityBlockSymbolsCount(0)
            {
            ArrayResize(m_minRRByCluster, 10);
            ArrayInitialize(m_minRRByCluster, 2.0);
            m_minRRByCluster[MEAN_REVERSION_CLUSTER] = 1.5;
        
            ArrayResize(m_symbolCyclesSinceIndicator, 50);
            ArrayResize(m_symbolCyclesSinceIndicatorValues, 50);
            for(int _i = 0; _i < 50; _i++)
            {
                m_symbolCyclesSinceIndicator[_i] = "";
                m_symbolCyclesSinceIndicatorValues[_i] = 0;
            }

            ArrayResize(m_symbolHybridGateRelaxedKeys, 50);
            ArrayResize(m_symbolHybridGateRelaxedValues, 50);
            for(int _j = 0; _j < 50; _j++)
            {
                m_symbolHybridGateRelaxedKeys[_j] = "";
                m_symbolHybridGateRelaxedValues[_j] = false;
            }
        }
    
    
    // Shrink-only against the approved lot: the authority ladder tops out at 1.0 and the PROVEN_AI
    // promotion floor is capped at 0.75, so nothing here sizes a candidate larger.
    // Floors to SYMBOL_VOLUME_STEP by hand because CPositionSizer::NormalizeVolume clamps UP to
    // SYMBOL_VOLUME_MIN, which would return the whole reduction; a lot under broker min is refused.
    bool ScaleLotByLiveAuthority(STradeCandidate &candidate, const double riskMult, const string corrId)
    {
        string symbol = candidate.symbol;
        double baseLot = candidate.lotSize;
        if(baseLot <= 0.0)
        {
            ReleaseCandidateReservation(candidate);
            return false;
        }

        if(riskMult >= 1.0)
            return true;

        if(riskMult <= 0.0)
        {
            ReleaseCandidateReservation(candidate);
            NoteAuthorityBlock(symbol);
            m_authorityBlockedTotal++;
            PrintFormat("[AUTHORITY-REJECT] %s | live-authority multiplier arrived as %.4f, which is not a valid scale | trade refused rather than sent unscaled | reason=%s",
                        symbol, riskMult, candidate.liveAuthorityReason);
            CJsonLogger::LogRiskEvent("AuthorityReject", symbol, "AUTHORITY_MULT_INVALID",
                                      "Live authority multiplier <= 0; candidate not sent", baseLot, riskMult, corrId);
            return false;
        }

        double step = SymbolInfoDouble(symbol, SYMBOL_VOLUME_STEP);
        double minLot = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MIN);
        double scaled = baseLot * riskMult;
        if(step > 0.0)
            scaled = NormalizeDouble((long)MathFloor(scaled / step + 1e-9) * step, 8);

        if(scaled < minLot)
        {
            ReleaseCandidateReservation(candidate);
            // Rounding UP to the broker minimum was built here and then measured away: the multipliers
            // that reach this branch are far below 1 (bootstrapMult 0.50 times drawdown/session factors;
            // the logged cases carried mult ~0.004 against base 0.01), so the ladder was asking for
            // essentially no risk and the minimum lot was 250x that ask. A 7-day window with the round-up
            // ran -3.32% on 321 fills against the same window without it at -0.80% on 302 fills, so the
            // shrink decision stands and the trade is refused rather than over-risked.
            int symbolBlocks = NoteAuthorityBlock(symbol);
            m_authorityBlockedTotal++;
            PrintFormat("[AUTHORITY-REJECT] %s | authority mult=%.2f sizes the trade %.4f below broker min %.4f | REFUSED, not rounded up | reason=%s | symbol_refusals=%d session_total=%d",
                        symbol, riskMult, scaled, minLot, candidate.liveAuthorityReason,
                        symbolBlocks, m_authorityBlockedTotal);
            PrintFormat("[AUTHORITY-REJECT] %s | this symbol is dark at the current authority level; it returns only when the stop widens, equity grows, or the AUTHORITY_MIN_* floors / ladder rungs are revisited",
                        symbol);
            CJsonLogger::LogRiskEvent("AuthorityReject", symbol, "AUTHORITY_LOT_BELOW_MIN",
                                      StringFormat("scaled %.4f < broker min %.4f at mult %.2f", scaled, minLot, riskMult),
                                      baseLot, scaled, corrId);
            return false;
        }

        if(scaled < baseLot)
        {
            double newRiskPct = candidate.riskPercent * (scaled / baseLot);
            PrintFormat("[AUTHORITY-REDUCED] %s | mult=%.2f | lot %.4f->%.4f | risk %.3f%%->%.3f%% | reason=%s",
                        symbol, riskMult, baseLot, scaled, candidate.riskPercent, newRiskPct,
                        candidate.liveAuthorityReason);
            CJsonLogger::LogInfo("AuthorityDecision",
                                 StringFormat("AUTHORITY_REDUCED symbol=%s mult=%.2f lot=%.4f->%.4f", symbol, riskMult, baseLot, scaled),
                                 corrId);
            // candidate.riskPercent feeds EAOrchestrator's RegisterExecutedTradeRisk, so it must
            // follow the shrunk lot or the daily budget is charged for risk never taken.
            candidate.riskPercent = newRiskPct;
            candidate.lotSize = scaled;
            if(candidate.virtualReservationOwnerTag != "" && m_riskManager != NULL)
                m_riskManager.UpdateVirtualPositionRisk(candidate.virtualReservationOwnerTag, scaled, newRiskPct);
        }
        return true;
    }


    void SetDependencies(CUnifiedRiskManager* risk, CPositionSizer* sizer, CTradeManager* trade,
                         CPerformanceAnalytics* perf, CDerivAssetProfiler* derivProf)
    {
        m_riskManager = risk;
        m_positionSizer = sizer;
        m_tradeManager = trade;
        m_performanceAnalytics = perf;
        m_derivProfiler = derivProf;
    }
    
    bool Initialize(CPositionSizer* sizer, CUnifiedRiskManager* risk,
                    CRiskTierManager* riskTierMgr, CCompoundingTierManager* compoundingTierMgr,
                    CFamilyStrategyWeightMatrix* familyWeightMatrix,
                    CSessionWeightManager* sessionWeightMgr,
                    CSkewStepAnalyzer* skewStepAnalyzer)
    {
        m_positionSizer = sizer;
        m_riskManager = risk;
        m_riskTierManager = riskTierMgr;
        m_compoundingTierManager = compoundingTierMgr;
        m_familyWeightMatrix = familyWeightMatrix;
        m_sessionWeightManager = sessionWeightMgr;
        m_skewStepAnalyzer = skewStepAnalyzer;
        return true;
    }
    
     void Configure(double minRRDefault, double minRRMeanRev,
                    double maxSpreadTpRatio, double aiDDSizingLimit,
                   bool antiMartingale, int maxPosPerSymbol,
                   int hybridRelaxCycles, double aiStandaloneConf, double aiRelaxedConf)
    {
        m_minRRDefault = minRRDefault;
        m_minRRMeanReversion = minRRMeanRev;
        m_maxSpreadToTpRatio = maxSpreadTpRatio;
        m_aiDrawdownSizingLimit = aiDDSizingLimit;
        m_antiMartingaleEnabled = antiMartingale;
        m_maxPositionsPerSymbol = maxPosPerSymbol;
        m_hybridGateRelaxAfterCycles = hybridRelaxCycles;
        m_aiStandaloneMinConfidence = aiStandaloneConf;
        m_aiStandaloneRelaxedConfidence = aiRelaxedConf;
    }

    // Stop-geometry arm selector. Called once at init; 0/0 keeps the resolver on its shipped path.
    void ConfigureStopGeometry(int atrTimeframe, double swingSnapMin, double swingSnapMax,
                               double swingSnapBuffer, int swingSnapLookback)
    {
        m_stopAtrTimeframe = atrTimeframe;
        m_swingSnapAtrMin = swingSnapMin;
        m_swingSnapAtrMax = swingSnapMax;
        m_swingSnapBufferPips = swingSnapBuffer;
        m_swingSnapLookbackBars = swingSnapLookback;
    }

    // Swing snap: move the stop just past the most recent H1 swing when that stop is tighter than the
    // designed one but still sits inside the configured ATR band. Returns false (and changes nothing)
    // when the switch is off, the band is not satisfied, or no swing exists.
    bool ApplySwingSnap(const string symbol, bool isBuy, double price, double atrValue,
                        double &stopLossPips, double &takeProfitPips, double minRR)
    {
        if(m_swingSnapAtrMin <= 0.0 || m_swingSnapAtrMax < m_swingSnapAtrMin || atrValue <= 0.0)
            return false;

        int lookback = MathMax(3, m_swingSnapLookbackBars);
        double high[], low[];
        if(CopyHigh(symbol, PERIOD_H1, 0, lookback + 2, high) < lookback + 2)
            return false;
        if(CopyLow(symbol, PERIOD_H1, 0, lookback + 2, low) < lookback + 2)
            return false;

        // ArraySetAsSeries is not needed: CopyHigh returns bar 0 first by default for the requested range.
        double swing = 0.0;
        for(int i = 1; i <= lookback; i++)
        {
            bool isHigh = (high[i] > high[i-1]) && (high[i] > high[i+1]);
            bool isLow  = (low[i] < low[i-1])  && (low[i] < low[i+1]);
            if(isBuy && isLow)  { swing = low[i];  break; }
            if(!isBuy && isHigh){ swing = high[i]; break; }
        }
        if(swing <= 0.0)
            return false;

        double point = SymbolInfoDouble(symbol, SYMBOL_POINT);
        int digits = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);
        if(point <= 0.0) return false;
        double pip = ((digits == 3 || digits == 5) ? 10.0 : 1.0) * point;
        double buffer = m_swingSnapBufferPips * pip;

        double swSL = isBuy ? (swing - buffer) : (swing + buffer);
        double sd = isBuy ? (price - swSL) : (swSL - price);
        if(sd <= 0.0) return false;

        double designed = stopLossPips * point;
        double bandMin = m_swingSnapAtrMin * atrValue;
        double bandMax = m_swingSnapAtrMax * atrValue;
        if(!(sd < designed && sd >= bandMin && sd <= bandMax))
            return false;

        stopLossPips = sd / point;
        takeProfitPips = MathMax(takeProfitPips, stopLossPips * minRR);
        PrintFormat("[STOP-SWING-SNAP] %s | %s | designed=%.1f snapped=%.1f atr=%.5f band=[%.2f,%.2f]",
                    symbol, (isBuy ? "BUY" : "SELL"), designed / point, stopLossPips, atrValue,
                    bandMin / point, bandMax / point);
        return true;
    }

    // The resolver owns the bar it compares; handing it this symbol's floor is what keeps
    // [HYBRID-GATE-RELAXED] and [AUTHORITY-REJECT] naming the same number.
    double EffectiveStandaloneConfidenceFloor(const string symbol)
    {
        return GetHybridGateRelaxed(symbol) ? m_aiStandaloneRelaxedConfidence : m_aiStandaloneMinConfidence;
    }
    
        // `useStrategyStops` is a parameter rather than a read of `::InpUseStrategyStops`: an input only
        // exists in the program, so reading it here made this header uncompilable outside a .mq5 and
        // dragged two other orchestration headers into the same dependency. The EA passes its input in.
        bool BuildCandidate(const string symbol, ENUM_TRADE_SIGNAL signal, double confidence,
                            int confluence, const SConsensusDecisionContext& ctx,
                            CEnterpriseStrategyManager* manager, ulong scanCycleId,
                            STradeCandidate &candidate, bool useStrategyStops = true,
                            const string corrId = "", double symbolStreakScale = 1.0,
                            const string intentId = "")
    {
        candidate.intentId = intentId;
        candidate.failureReason = "";
        if(signal == TRADE_SIGNAL_NONE) return RejectCandidate(candidate, "no_consensus_signal");
        
        candidate.symbol = symbol;
        candidate.orderType = (signal == TRADE_SIGNAL_BUY) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
        candidate.confidence = confidence;
        candidate.qualityScore = ctx.directionalQuality;
        candidate.convictionScore = ctx.convictionScore;
        candidate.readinessScore = ctx.readinessScore;
        candidate.contextScore = ctx.contextScore;
        candidate.costScore = ctx.costScore;
        candidate.requestTime = TimeCurrent();
        
        string roleTag = "PRIMARY_ALPHA", clusterTag = "NONE", clusterCode = "N", contribSummary = "";
        string contributorsList[];
        manager.GetLastSignalExecutionContext(roleTag, clusterTag, clusterCode, contribSummary);
        manager.GetLastSignalContributors(contributorsList);
        
        candidate.strategyRole = roleTag;
        candidate.strategyCluster = clusterTag;
        candidate.clusterCode = clusterCode;
        candidate.contributorSummary = contribSummary;
        
        candidate.hasAIContributor = ContributorsIncludeAI(contributorsList);
        candidate.hasONNXContributor = ContributorsIncludeONNX(contributorsList);
        candidate.hasNeuralNetContributor = ContributorsIncludeNeuralNet(contributorsList);
        candidate.hasIndicatorContributor = ContributorsIncludeIndicator(contributorsList);
        candidate.indicatorContributorCount = CountIndicatorContributors(contributorsList);
        
                        int cyclesSinceIndicator = GetCyclesSinceIndicatorSignal(symbol);
                        bool hybridGateRelaxed = GetHybridGateRelaxed(symbol);

                        if(candidate.hasIndicatorContributor)
                                                {
                                                    if(hybridGateRelaxed)
                                                    {
                                                        if(corrId != "")
                                                        {
                                                            CJsonLogger::LogInfo("CANDIDATE_BUILDER", "Hybrid gate restored - indicator signal detected", "HYBRID_GATE_RESTORED", symbol, corrId, 
                                                                "{\"threshold\":" + DoubleToString(m_aiStandaloneMinConfidence, 3) + "}");
                                                        }
                                                        PrintFormat("[HYBRID-GATE-RESTORED] %s | Indicator signal detected, AI threshold restored to %.3f",
                                                                    symbol, m_aiStandaloneMinConfidence);
                                                    }
                                                    SetCyclesSinceIndicatorSignal(symbol, 0);
                                                    SetHybridGateRelaxed(symbol, false);
                                                }
                                                else if(cyclesSinceIndicator > m_hybridGateRelaxAfterCycles && !hybridGateRelaxed)
                                                {
                                                    SetHybridGateRelaxed(symbol, true);
                                                    if(corrId != "")
                                                    {
                                                        CJsonLogger::LogInfo("CANDIDATE_BUILDER", "Hybrid gate relaxed - no indicator signals", "HYBRID_GATE_RELAXED", symbol, corrId, 
                                                            "{\"cycles\":" + IntegerToString(cyclesSinceIndicator) + ",\"threshold_from\":" + DoubleToString(m_aiStandaloneMinConfidence, 3) + ",\"threshold_to\":" + DoubleToString(m_aiStandaloneRelaxedConfidence, 3) + "}");
                                                    }
                                                    PrintFormat("[HYBRID-GATE-RELAXED] %s | No indicator signals for %d cycles, AI threshold %.3f -> %.3f",
                                                                symbol, cyclesSinceIndicator, m_aiStandaloneMinConfidence, m_aiStandaloneRelaxedConfidence);
                                                }
        
                if(!candidate.hasIndicatorContributor)
                {
                    IncrementCyclesSinceIndicatorSignal(symbol);
                }

        // Mode admission (INDICATOR_ONLY / AI_ONLY vetoes) is CLiveAuthorityResolver's, run by
        // EAOrchestrator after BuildCandidate returns.
        
        candidate.entryPrice = (signal == TRADE_SIGNAL_BUY) 
            ? SymbolInfoDouble(symbol, SYMBOL_ASK) 
            : SymbolInfoDouble(symbol, SYMBOL_BID);
        
        if(candidate.entryPrice <= 0)
            return RejectCandidate(candidate, "entry_price_unavailable");
        
        // useStrategyStops (EA default true) prefers the strategy's designed SL/TP, quoted in pips.
        double propSL = 0.0, propTP = 0.0;
        bool useStratStops = useStrategyStops && manager.GetConsensusProposedStops(signal, propSL, propTP);
        if(!CalculateStops(symbol, signal, candidate, ctx, useStratStops, propSL, propTP))
            return RejectCandidate(candidate, "stop_calculation_failed");
        
        if(!CheckExecutionCost(symbol, candidate))
            return RejectCandidate(candidate, "execution_cost_gate");
        
        if(!CheckAccountCapacity(symbol, candidate))
            return RejectCandidate(candidate, "account_capacity_gate");
        
        double requestedRisk = m_riskManager.GetActiveRiskPerTradePercent();
        
        double proposedRisk = m_riskManager.GetRecommendedRiskPerTradePercent(requestedRisk);
        if(proposedRisk <= 0)
        {
            PrintFormat("[CANDIDATE-BUILDER] %s | risk capped to 0", symbol);
            return RejectCandidate(candidate, "risk_budget_zero");
        }
        
        if(!CheckSymbolPositionLimit(symbol, candidate))
            return RejectCandidate(candidate, "symbol_position_limit");
        
        STradeValidationRequest tradeReq;
        tradeReq.symbol = symbol;
        tradeReq.orderType = candidate.orderType;
        tradeReq.lotSize = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MIN);
        tradeReq.stopLossPips = candidate.stopLossPips;
        tradeReq.takeProfitPips = candidate.takeProfitPips;
        tradeReq.confidence = candidate.confidence;
        tradeReq.strategy = "EnterpriseConsensus";
        tradeReq.reasoning = candidate.reasoning;
        tradeReq.strategyRole = roleTag;
        tradeReq.strategyCluster = clusterTag;
        tradeReq.contributorContext = contribSummary;
        tradeReq.clusterCode = clusterCode;
        tradeReq.requestTime = TimeCurrent();
        
        // The gate runs once, after the lot is final (below): each approval keeps a virtual
        // reservation until its TTL, so a second call would double-count portfolio risk.
        // Batch 278: the second reader of VolReg_RiskScale. Risk is scaled before the sizer
        // runs so the lot and the booked riskPercent stay the same number - scaling the lot
        // afterwards would leave candidate.riskPercent describing a trade that does not
        // exist (the Batch 251 shape). The per-trade cap and the daily budget below still
        // clamp whatever this produces, and an unknown model (-1.0) changes nothing.
                const double volScale = VolReg_RiskScale(symbol);
                if(volScale > 0.0 && volScale < 1.0)
                {
                    static datetime s_lastVolSizeLog = 0;
                    const double scaledRisk = proposedRisk * volScale;
                    if(TimeCurrent() - s_lastVolSizeLog >= 300)
                    {
                        s_lastVolSizeLog = TimeCurrent();
                        PrintFormat("[VOL-SIZE] %s | p(expansion)=%.3f | risk %.2f%% -> %.2f%% (scale %.2f, confidence band %.2f-%.2f)",
                                    symbol, VolReg_Probability(symbol), proposedRisk, scaledRisk,
                                    volScale, VOLREG_COMPRESSION_VETO, VOLREG_COMPRESSION_MAX);
                    }
                    proposedRisk = scaledRisk;
                }

                // Batch 287: per-symbol loss-streak sizing. The caller (EAOrchestrator) passes a scale below 1.0 when
                // this symbol is in a losing run. Applied to the risk fraction BEFORE the sizer, exactly like the
                // volatility band above and for the same reason: the lot and the booked riskPercent must stay one
                // number. Unlike a held entry, this keeps the slot usable - Batch 286 measured that refusing the row
                // hands its risk budget to the next symbol and moved a window from +0.983% to -3.767%.
                if(symbolStreakScale > 0.0 && symbolStreakScale < 1.0 && proposedRisk > 0.0)
                {
                    static datetime s_lastStreakSizeLog = 0;
                    const double scaledRisk = proposedRisk * symbolStreakScale;
                    if(TimeCurrent() - s_lastStreakSizeLog >= 300)
                    {
                        s_lastStreakSizeLog = TimeCurrent();
                        PrintFormat("[STREAK-SIZE] %s | losing run %d | risk %.2f%% -> %.2f%% (scale %.2f)",
                                    symbol, manager.GetSymbolLossStreak(), proposedRisk, scaledRisk, symbolStreakScale);
                    }
                    proposedRisk = scaledRisk;
                }

                double lotSize = m_positionSizer.CalculatePositionSizeWithRisk(symbol, 
                                                                                candidate.stopLossPips, 
                                                                                proposedRisk, 
                                                                                candidate.confidence);
        
                double remainingDailyRisk = m_riskManager.GetRemainingDailyRiskPercent();
                if(lotSize > 0 && remainingDailyRisk > 0 && proposedRisk > 0)
                {
                    lotSize = m_positionSizer.CapLotForDailyBudget(symbol, candidate.orderType, lotSize,
                                                                    candidate.stopLossPips, proposedRisk,
                                                                    remainingDailyRisk, 0.30);
                }
        
        if(lotSize <= 0)
        {
            PrintFormat("[CANDIDATE-BUILDER] %s | position sizer returned 0 lot", symbol);
            return RejectCandidate(candidate, "position_sizer_zero_lot");
        }
        
        // VPIN reaches size through CVPINLotModifier (registered in the sizer chain) and vetoes
        // through CPostConsensusValidator; skew step, full margin and safe mode have no size hook.
        lotSize = ApplyDrawdownScaling(symbol, lotSize);
        if(lotSize <= 0.0)
            return RejectCandidate(candidate, "drawdown_scaling_zero_lot");
        lotSize = ApplyMomentumScaling(symbol, lotSize);
        double brokerMinLot = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MIN);
        double brokerMaxLot = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MAX);
        double volumeStep = SymbolInfoDouble(symbol, SYMBOL_VOLUME_STEP);
        bool volumeSpecValid = MathIsValidNumber(brokerMinLot) && brokerMinLot > 0.0 &&
                          MathIsValidNumber(brokerMaxLot) && brokerMaxLot >= brokerMinLot &&
                          MathIsValidNumber(volumeStep) && volumeStep > 0.0;
        if(!volumeSpecValid)
        {
            return RejectCandidate(candidate, "broker_volume_spec_unavailable");
        }
        if(lotSize < brokerMinLot)
        {
            if(lotSize <= 0.0)
                return RejectCandidate(candidate, "nonpositive_lot_before_floor");
            SPositionSizingParams sizingParams = m_positionSizer.GetParameters();
            double uplift = brokerMinLot / lotSize;
            if(!sizingParams.allowMinLotRoundUp)
            {
                PrintFormat("[RISK-GATE-REJECT] %s | reason=lot_below_min_roundup_disabled | lot=%.4f | broker_min=%.4f",
                            symbol, lotSize, brokerMinLot);
                return RejectCandidate(candidate, "minimum_lot_roundup_disabled");
            }
            if(uplift > sizingParams.minLotRiskMultiplier)
            {
                PrintFormat("[RISK-GATE-REJECT] %s | reason=lot_floor_risk_multiplier | lot=%.4f | broker_min=%.4f | uplift=%.2fx > cap=%.2fx",
                            symbol, lotSize, brokerMinLot, uplift, sizingParams.minLotRiskMultiplier);
                return RejectCandidate(candidate, "minimum_lot_risk_multiplier");
            }
            PrintFormat("[RISK-LOT-FLOOR] %s | lot %.4f -> %.4f | uplift=%.2fx <= cap=%.2fx",
                        symbol, lotSize, brokerMinLot, uplift, sizingParams.minLotRiskMultiplier);
            lotSize = brokerMinLot;
        }
        
        double normalizedLot = CTradeMgrPricing::NormalizeVolume(symbol, lotSize);
        if(!MathIsValidNumber(normalizedLot) || normalizedLot <= 0.0)
            return RejectCandidate(candidate, "volume_normalization_failed");
        if(normalizedLot < brokerMinLot || normalizedLot > brokerMaxLot || normalizedLot > lotSize)
            return RejectCandidate(candidate, "normalized_volume_out_of_bounds");
        if(normalizedLot < lotSize)
            lotSize = normalizedLot;
        candidate.lotSize = lotSize;

        // Per-trade cap clamp: the lot here is the product of the modifiers above, so it is checked
        // against GetEffectiveRiskPerTrade before the full gate sees it at its final value.
        double finalTradeRisk = m_riskManager.CalculateTradeRisk(symbol, candidate.lotSize, candidate.stopLossPips);
        // A non-positive value means the broker could not price the stop. Substituting proposedRisk here,
        // the number the plan wanted, would let an unmeasurable trade pass the cap by construction.
        if(finalTradeRisk <= 0.0)
        {
            PrintFormat("[RISK-GATE-REJECT] %s | reason=risk_unmeasurable | lot=%.4f | stop=%.1f pips | the stop cannot be priced, so the risk cannot be capped",
                        symbol, candidate.lotSize, candidate.stopLossPips);
            return RejectCandidate(candidate, "risk_unmeasurable");
        }
        double riskDenom = CRiskMath::GetRiskDenominator();
        double finalRiskPct = (riskDenom > 0.0) ? (finalTradeRisk / riskDenom) * 100.0 : proposedRisk;
        double riskCap = m_riskManager.GetEffectiveRiskPerTrade(symbol);
        if(riskCap <= 0.0)
        {
            // Kill-switch: risk is disabled for this symbol — do not trade.
            PrintFormat("[RISK-GATE-REJECT] %s | reason=risk_disabled | cap=%.2f%%", symbol, riskCap);
            return RejectCandidate(candidate, "risk_cap_disabled");
        }
        if(finalRiskPct > riskCap)
        {
            // CLAMP the lot so realized risk equals the cap rather than rejecting the candidate:
            // compliance holds and the multi-strategy basket is not starved of signals.
            double compliantLot = candidate.lotSize * (riskCap / finalRiskPct);
            double stepLot = SymbolInfoDouble(symbol, SYMBOL_VOLUME_STEP);
            if(stepLot > 0.0)
                compliantLot = NormalizeDouble((long)MathFloor(compliantLot / stepLot + 1e-9) * stepLot, 8);
            double brokerMinLot = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MIN);
            if(compliantLot < brokerMinLot)
            {
                // Broker minimum already carries more than the cap: refuse rather than round up,
                // which would ship the over-risk trade while booking riskPercent at the cap.
                PrintFormat("[RISK-GATE-REJECT] %s | reason=compliant_lot_below_min | needed=%.4f | broker_min=%.4f | risk=%.3f%% | cap=%.3f%%",
                            symbol, compliantLot, brokerMinLot, finalRiskPct, riskCap);
                CJsonLogger::LogRiskEvent("RiskGateReject", symbol, "COMPLIANT_LOT_BELOW_MIN",
                    StringFormat("Lot needed to meet cap %.4f < broker min %.4f at risk %.3f%% vs cap %.3f%%",
                                 compliantLot, brokerMinLot, finalRiskPct, riskCap),
                    compliantLot, brokerMinLot, corrId);
                return RejectCandidate(candidate, "risk_cap_requires_below_minimum_lot");
            }
            PrintFormat("[RISK-GATE-CLAMP] %s | final_lot=%.4f -> %.4f | risk=%.3f%% -> cap=%.3f%%",
                        symbol, lotSize, compliantLot, finalRiskPct, riskCap);
            candidate.lotSize = compliantLot;
            // Floor-to-step keeps real risk at or under the cap, so booking the cap is conservative.
            finalRiskPct = riskCap;
        }
        candidate.riskPercent = finalRiskPct;

        // The full gate sees the lot this candidate actually ships with. It used to run at
        // SYMBOL_VOLUME_MIN before sizing, so correlation, portfolio and budget decisions were all
        // made about a 0.01-lot trade and the returned adjustedLotSize had no consumer at all.
        tradeReq.lotSize = candidate.lotSize;
        SValidationResult riskResult;
        riskResult = m_riskManager.ValidateTradeRequest(tradeReq, "final-lot", corrId);
        if(!riskResult.approved)
        {
            PrintFormat("[RISK-GATE-REJECT] %s | reason=final_lot_validation | lot=%.4f | risk=%.3f%% | %s",
                        symbol, candidate.lotSize, candidate.riskPercent, riskResult.message);
            CJsonLogger::LogRiskEvent("RiskGateReject", symbol, "FINAL_LOT_VALIDATION",
                StringFormat("Lot %.4f at %.3f%% rejected: %s",
                             candidate.lotSize, candidate.riskPercent, riskResult.message),
                candidate.lotSize, candidate.riskPercent, corrId);
            return RejectCandidate(candidate, riskResult.message);
        }
        candidate.virtualReservationOwnerTag = riskResult.virtualReservationOwnerTag;

        // Shrink-only adoption: the pipeline can raise adjustedLotSize to the broker minimum, and
        // taking that back would ship more than the sizing above decided.
        if(riskResult.adjustedLotSize > 0.0 && riskResult.adjustedLotSize < candidate.lotSize)
        {
            double volStep = SymbolInfoDouble(symbol, SYMBOL_VOLUME_STEP);
            double adoptedLot = (volStep > 0.0)
                ? NormalizeDouble((long)MathFloor(riskResult.adjustedLotSize / volStep + 1e-9) * volStep, 8)
                : riskResult.adjustedLotSize;
            if(adoptedLot < brokerMinLot)
            {
                ReleaseCandidateReservation(candidate);
                PrintFormat("[RISK-GATE-REJECT] %s | reason=adjusted_lot_below_min | adjusted=%.4f | broker_min=%.4f | %s",
                            symbol, adoptedLot, brokerMinLot, riskResult.message);
                CJsonLogger::LogRiskEvent("RiskGateReject", symbol, "ADJUSTED_LOT_BELOW_MIN",
                    StringFormat("Risk manager asked for %.4f, below broker min %.4f: %s",
                                 adoptedLot, brokerMinLot, riskResult.message),
                 adoptedLot, brokerMinLot, corrId);
                return RejectCandidate(candidate, "adjusted_lot_below_minimum");
            }
            double adoptedRisk = m_riskManager.CalculateTradeRisk(symbol, adoptedLot, candidate.stopLossPips);
            // An adopted lot that the broker cannot price is refused, not booked at the previous percentage.
            if(adoptedRisk <= 0.0)
            {
                ReleaseCandidateReservation(candidate);
                PrintFormat("[RISK-GATE-REJECT] %s | reason=risk_unmeasurable_after_adjust | lot=%.4f | %s",
                            symbol, adoptedLot, riskResult.message);
                return RejectCandidate(candidate, "adjusted_risk_unmeasurable");
            }
            double adoptedPct = (riskDenom > 0.0) ? (adoptedRisk / riskDenom) * 100.0 : candidate.riskPercent;
            PrintFormat("[RISK-GATE-ADJUST] %s | lot=%.4f -> %.4f | risk=%.3f%% -> %.3f%% | %s",
                        symbol, candidate.lotSize, adoptedLot, candidate.riskPercent, adoptedPct, riskResult.message);
            candidate.lotSize = adoptedLot;
            candidate.riskPercent = adoptedPct;
        }
        
        candidate.reasoning = StringFormat("role=%s | cluster=%s | contributors=%s | conviction=%.2f | readiness=%.2f | context=%.2f | cost=%.2f",
                                           roleTag, clusterTag, contribSummary,
                                           ctx.convictionScore, ctx.readinessScore, ctx.contextScore, ctx.costScore);
        

        return true;
    }
    
    
    bool CalculateStops(const string symbol, ENUM_TRADE_SIGNAL signal, STradeCandidate &candidate,
                        const SConsensusDecisionContext& ctx,
                        bool useStrategyStops = false, double proposedSL = 0.0, double proposedTP = 0.0)
    {
        double point = SymbolInfoDouble(symbol, SYMBOL_POINT);
        if(!MathIsValidNumber(point) || point <= 0.0 ||
           !MathIsValidNumber(candidate.entryPrice) || candidate.entryPrice <= 0.0)
        {
            PrintFormat("[CANDIDATE-BUILDER] %s | stop geometry unavailable: invalid point or entry price", symbol);
            return false;
        }

        MqlTick tick;
        if(!SymbolInfoTick(symbol, tick) ||
           !MathIsValidNumber(tick.bid) || !MathIsValidNumber(tick.ask) ||
           tick.bid <= 0.0 || tick.ask <= tick.bid)
        {
            PrintFormat("[CANDIDATE-BUILDER] %s | stop geometry unavailable: invalid quote", symbol);
            return false;
        }
        
        bool isSynthetic = IsSyntheticIndexSymbolName(symbol);

        // minRR is resolved first because every stop branch below applies it.
        double minRR = m_minRRDefault;
        if(ctx.dominantCluster == MEAN_REVERSION_CLUSTER)
            minRR = m_minRRMeanReversion;
        
        // ATR14 through the shared handle cache. Missing volatility cannot be replaced with an
        // invented price-percentage stop; explicit strategy stops remain valid without this fallback.
        ENUM_TIMEFRAMES atrTf = (m_stopAtrTimeframe == 1) ? PERIOD_H1 : PERIOD_CURRENT;
        double atrValue = CTradeMgrPricing::CalculateATR(symbol, atrTf, 14);
        const bool hasStrategyStop = useStrategyStops && proposedSL > 0.0 &&
                                     MathIsValidNumber(proposedSL);
        if(!hasStrategyStop &&
           (!(atrValue > 0.0) || !MathIsValidNumber(atrValue)))
        {
            PrintFormat("[CANDIDATE-BUILDER] %s | required ATR unavailable on %s", symbol, EnumToString(atrTf));
            return false;
        }
        
        double stopLossPips = 0;
        double takeProfitPips = 0;

        if(hasStrategyStop)
        {
            stopLossPips = proposedSL;
            takeProfitPips = (proposedTP > 0) ? proposedTP : proposedSL * minRR;
            if(takeProfitPips < stopLossPips * minRR)
                takeProfitPips = stopLossPips * minRR;
            PrintFormat("[CANDIDATE-BUILDER] %s | FINDING0 strategy-proposed stops | SL=%.1f TP=%.1f minRR=%.2f",
                        symbol, stopLossPips, takeProfitPips, minRR);
        }
        else
        {
            if(isSynthetic)
                stopLossPips = (atrValue * 1.5) / point;
            else
                stopLossPips = (atrValue / point) * 2.0;
            takeProfitPips = stopLossPips * minRR;
        }
        
        // GetMinimumStopDistance() answers in price units, so it is divided by point before it is
        // compared with STOPS_LEVEL; unconverted it was ~1e5 times too small and silently lost the
        // broker's spread-folded minimum. With no trade manager the raw STOPS_LEVEL points are used.
        int stopLevelPts = (int)SymbolInfoInteger(symbol, SYMBOL_TRADE_STOPS_LEVEL);
        double brokerMinPoints = (m_tradeManager != NULL)
                                     ? m_tradeManager.GetMinimumStopDistance(symbol) / point
                                     : (double)stopLevelPts;
        
        double spreadPoints = (tick.ask - tick.bid) / point;
        
        double minSlPips = MathMax((double)MathMax(brokerMinPoints, stopLevelPts) * 1.50,
                                   MathMax(spreadPoints * 3.0, 8.0));
        double priceCapPips = (candidate.entryPrice * (isSynthetic ? 0.010 : 0.003)) / point;
        // The % -of-price ceiling is a bound for missing volatility data, not the stop itself: on the
        // synthetics it sat below 2*ATR, so every stop pinned at it, TP came out at 2x that, and the cost
        // gate then vetoed on a ratio built from the spread floor. A stop may widen to 3 ATR; the lot
        // shrinks to keep the same currency risk, and the per-trade cap and final gate still bind.
        double atrPips = (point > 0.0) ? atrValue / point : 0.0;
        double maxSlPips = (atrPips > 0.0) ? MathMax(priceCapPips, 3.0 * atrPips) : priceCapPips;
        if(maxSlPips < minSlPips) maxSlPips = minSlPips;
        
        double intendedSlPips = stopLossPips;
        stopLossPips = MathMax(minSlPips, MathMin(maxSlPips, stopLossPips));
        // minRR floors the R:R of the stop actually taken; as MathMin it capped every wider strategy TP at
        // minRR, and a shorter TP is also what makes the execution-cost ratio below fail.
        takeProfitPips = MathMax(takeProfitPips, stopLossPips * minRR);

        // Names the arithmetic before CheckExecutionCost can report it as a market reading: when the spread
        // floor is wider than the designed stop, TP becomes 3*spread*minRR and the cost ratio is fixed at
        // 1/(3*minRR) regardless of the symbol, so every candidate on it is vetoed.
        if(intendedSlPips < minSlPips && spreadPoints > 0.0 && takeProfitPips > 0.0)
            PrintFormat("[CANDIDATE-BUILDER] %s | stop pinned to floor | designed=%.1f floor=%.1f spread=%.1f | tp=%.1f costRatio=%.3f limit=%.3f",
                        symbol, intendedSlPips, minSlPips, spreadPoints, takeProfitPips,
                        spreadPoints / takeProfitPips, m_maxSpreadToTpRatio);
        
        // Swing snap runs after the clamp, on the shipped stop, and only when the arm turns it on.
        ApplySwingSnap(symbol, (candidate.orderType == ORDER_TYPE_BUY), candidate.entryPrice, atrValue,
                       stopLossPips, takeProfitPips, minRR);

        candidate.stopLossPips = stopLossPips;
        candidate.takeProfitPips = takeProfitPips;
        
        return true;
    }
    
    bool CheckExecutionCost(const string symbol, const STradeCandidate &candidate)
    {
        double point = SymbolInfoDouble(symbol, SYMBOL_POINT);
        if(!MathIsValidNumber(point) || point <= 0.0) return false;

        MqlTick tick;
        if(!SymbolInfoTick(symbol, tick) ||
           !MathIsValidNumber(tick.bid) || !MathIsValidNumber(tick.ask) ||
           tick.bid <= 0.0 || tick.ask <= tick.bid) return false;
        
        double spreadPoints = (tick.ask - tick.bid) / point;
        if(spreadPoints > 0 && candidate.takeProfitPips > 0)
        {
            double costRatio = spreadPoints / candidate.takeProfitPips;
            if(costRatio > m_maxSpreadToTpRatio)
            {
                PrintFormat("[CANDIDATE-BUILDER] %s | execution cost too high: spread=%.1f tp=%.1f ratio=%.3f > %.3f",
                            symbol, spreadPoints, candidate.takeProfitPips, costRatio, m_maxSpreadToTpRatio);
                return false;
            }
        }
        return true;
    }
    
    bool CheckAccountCapacity(const string symbol, const STradeCandidate &candidate)
    {
        // Smoke check at the broker minimum: candidate.lotSize is not decided until after this call,
        // and the risk pipeline's own margin step now sees the final lot.
        double minLot = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MIN);
        double marginRequired = 0;
        
        if(!OrderCalcMargin(candidate.orderType, symbol, minLot, candidate.entryPrice, marginRequired) ||
           !MathIsValidNumber(marginRequired) || marginRequired <= 0.0)
        {
            PrintFormat("[CANDIDATE-BUILDER] %s | broker margin unavailable: refusing candidate", symbol);
            return false;
        }

        double freeMargin = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
        if(!MathIsValidNumber(freeMargin) || freeMargin <= 0.0 || freeMargin < marginRequired)
        {
            PrintFormat("[CANDIDATE-BUILDER] %s | insufficient margin: free=%.2f req=%.2f",
                        symbol, freeMargin, marginRequired);
            return false;
        }
        return true;
    }
    
    bool CheckSymbolPositionLimit(const string symbol, const STradeCandidate &candidate)
    {
        if(m_maxPositionsPerSymbol <= 0) return true;
        
        int existingCount = 0;
        for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
            ulong ticket = PositionGetTicket(i);
            if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
            // A NULL trade manager counts no positions, so this cap fails open instead of crashing.
            if(PositionGetString(POSITION_SYMBOL) == symbol && (m_tradeManager != NULL && m_tradeManager.IsEAOwnedMagic(PositionGetInteger(POSITION_MAGIC))))
                existingCount++;
        }
        
        if(existingCount >= m_maxPositionsPerSymbol)
        {
            PrintFormat("[CANDIDATE-BUILDER] %s | per-symbol limit reached: %d >= %d",
                        symbol, existingCount, m_maxPositionsPerSymbol);
            return false;
        }
        return true;
    }
    
    double ApplyDrawdownScaling(const string symbol, double lotSize)
    {
        if(!m_antiMartingaleEnabled) return lotSize;

        // Peak equity is the risk circuit breaker's high-water mark, not ACCOUNT_EQUITY.
        double peakEquity = (m_riskManager != NULL) ? m_riskManager.GetPeakEquity() : 0.0;
        double currentEquity = AccountInfoDouble(ACCOUNT_EQUITY);
        
        if(peakEquity > 0 && m_aiDrawdownSizingLimit > 0)
        {
            double dd = (peakEquity - currentEquity) / peakEquity;
            if(dd > 0)
            {
                double mult = MathMax(0.10, MathMin(1.0, 1.0 - (dd / MathMax(0.01, m_aiDrawdownSizingLimit))));
                double newLot = lotSize * mult;
                
                PrintFormat("[RISK-ADAPT] %s | dd=%.3f mult=%.3f lot=%.2f->%.2f",
                            symbol, dd, mult, lotSize, newLot);
                return newLot;
            }
        }
        return lotSize;
    }
    
    double ApplyMomentumScaling(const string symbol, double lotSize)
    {
        if(m_performanceAnalytics == NULL) return lotSize;
        
        double momentumScale = m_performanceAnalytics.CalculateMomentumScale();
        if(MathAbs(momentumScale - 1.0) > 0.001)
        {
            double newLot = lotSize * momentumScale;
            PrintFormat("[MOMENTUM-SCALE] %s | scale=%.2f | lot=%.2f->%.2f",
                        symbol, momentumScale, lotSize, newLot);
            return newLot;
        }
        return lotSize;
    }
    
    bool ContributorsIncludeAI(const string &contributors[])
    {
        for(int i = 0; i < ArraySize(contributors); i++)
            if(CatalogContributorIsAI(contributors[i])) return true;
        return false;
    }
    
    bool ContributorsIncludeONNX(const string &contributors[])
    {
        for(int i = 0; i < ArraySize(contributors); i++)
            if(CatalogContributorIsAIKind(contributors[i], CAT_AI_ONNX)) return true;
        return false;
    }

    // Only a candidate the net actually advocated may take a trade-linked label; reserving for an
    // indicator-only trade would credit the net with a decision it did not make.
    bool ContributorsIncludeNeuralNet(const string &contributors[])
    {
        for(int i = 0; i < ArraySize(contributors); i++)
            if(CatalogContributorIsAIKind(contributors[i], CAT_AI_NEURAL_NET)) return true;
        return false;
    }

};

#endif // CORE_ORCHESTRATION_CANDIDATE_BUILDER_MQH
