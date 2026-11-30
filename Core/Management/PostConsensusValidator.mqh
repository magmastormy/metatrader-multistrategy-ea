// Validation applied AFTER a consensus decision: hard spread cutoff, exogenous ATR/spread filters, the adaptive
// quality gate, OFI directional confirmation, VPIN toxicity - each of these can veto. The ATR 1.5-2.0 band is
// measured and logged only, because the ATR-derived stop already scales the lot for it.
// Implementation detail of EnterpriseStrategyManager.mqh; not standalone.
#ifndef POST_CONSENSUS_VALIDATOR_MQH
#define POST_CONSENSUS_VALIDATOR_MQH

#include "../Utils/Enums.mqh"                     // ENUM_TRADE_SIGNAL, SConsensusDecisionContext
#include "../Utils/JsonLogger.mqh"
#include "../Pipeline/UnifiedSignalPipeline.mqh"  // CUnifiedSignalPipeline::ApplySpreadFilter
#include "../Risk/VPINFilter.mqh"
#include "../Engines/OrderFlowImbalanceEngine.mqh"
#include "../Processing/MultiAssetProfiler.mqh"   // CMultiAssetProfiler, IsSyntheticAssetClass
#include "../../IndicatorManager.mqh"             // CIndicatorManager (ATR handles)
#include "StrategyStateReporter.mqh"              // ConsensusDecisionClassToString (static)

class CEnterpriseStrategyManager;   // forward: held only as a const pointer

// Spread-vs-ATR ratios for the exogenous gate. One source because SetValidatorConfig receives
// them from the orchestrator, which has no config field for either: passing anything other than
// these values would silently re-tune the gate.
#define VALIDATOR_BASE_SPREAD_ATR_RATIO       0.30
#define VALIDATOR_SYNTHETIC_SPREAD_ATR_RATIO  0.50

// Must stay a global struct: CPostConsensusValidator is declared before the manager,
// and MQL5 cannot name a type nested inside a class that is not yet declared.
// Also keeps clear of the unrelated SValidationResult in Core/Utils/Enums.mqh
// (approved/message), whose name this one used to shadow.
struct SPostConsensusValidation
{
    bool   passed;
    string vetoReason;
    double qualityScore;
    double tradeConfidence;
    double spreadScore;
    double atrRatio;
    bool   atrReady;
    double atrValue;
    double atrLongValue;

    SPostConsensusValidation() : passed(true), qualityScore(0), tradeConfidence(0),
                                 spreadScore(0), atrRatio(0),
                                 atrReady(false), atrValue(0), atrLongValue(0) {}
};

// Post-consensus validation facade over CEnterpriseStrategyManager
class CPostConsensusValidator
{
private:
    const CEnterpriseStrategyManager* m_src;

    //--- Validator configuration (owned here; no reader outside the validator methods)
    double m_validatorIntrabarMinQuality;
    double m_validatorNewBarMinQuality;
    double m_hardSpreadCutoffPoints;
    bool   m_enableOFIProxy;
    bool   m_enableVPINFilter;
    double m_baseSpreadATRRatio;
    double m_syntheticSpreadATRRatio;
    double m_atrCrisisRatioThreshold;
    double m_atrCrisisRatioThresholdSynthetic;
    double m_atrCrisisRatioThresholdVolatility;
    double m_atrCrisisRatioThresholdDefault;

public:
    CPostConsensusValidator() : m_src(NULL),
                                m_validatorIntrabarMinQuality(0.72),
                                m_validatorNewBarMinQuality(0.75),
                                // [BUGFIX] Cutoff tracks the configured max entry spread (InpMaxEntrySpreadPoints=15000):
                                // synthetic indices spread 1,727-11,140 pts, so the old 1000-pt default vetoed every one.
                                m_hardSpreadCutoffPoints(15000.0),
                                m_enableOFIProxy(false),
                                m_enableVPINFilter(false),
                                m_baseSpreadATRRatio(VALIDATOR_BASE_SPREAD_ATR_RATIO),
                                m_syntheticSpreadATRRatio(VALIDATOR_SYNTHETIC_SPREAD_ATR_RATIO),
                                m_atrCrisisRatioThreshold(5.0),
                                m_atrCrisisRatioThresholdSynthetic(15.0),
                                m_atrCrisisRatioThresholdVolatility(10.0),
                                m_atrCrisisRatioThresholdDefault(8.0) {}

    void SetSource(const CEnterpriseStrategyManager* src) { m_src = src; }

    SPostConsensusValidation ValidateSignal(const string symbol, ENUM_TRADE_SIGNAL signal, double confidence,
                                            int confluence, ENUM_SIGNAL_EVAL_MODE evalMode,
                                            const SConsensusDecisionContext& ctx,
                                            ulong scanCycleId, const string corrId = "");
    bool CheckHardSpreadCutoff(const string symbol, ENUM_TRADE_SIGNAL signal, double confidence,
                               int confluence, ulong scanCycleId, SPostConsensusValidation &result,
                               const string corrId = "");
    bool CheckExogenousFilters(const string symbol, ENUM_SIGNAL_EVAL_MODE evalMode,
                               bool &exogenousPass, string &exogenousReason,
                               double &atrValue, double &atrLongValue,
                               bool &atrReady, bool &atrLongReady,
                               SPostConsensusValidation &result,
                               ENUM_TRADE_SIGNAL signal, double confidence);
    bool   CheckOFIConfirmation(const string symbol, ENUM_TRADE_SIGNAL signal, double confidence, ulong scanCycleId, string &reason);
    bool   CheckVPINFilter(const string symbol, ENUM_TRADE_SIGNAL signal, double confidence, ulong scanCycleId, string &reason);
    double GetATRDirect(const string symbol, int period, bool &ready);
    double GetATRCrisisThreshold(const string symbol);
    bool   IsSyntheticSymbolForValidation(const string symbol);
    double GetAdaptiveQualityThreshold(const SConsensusDecisionContext& ctx, ENUM_SIGNAL_EVAL_MODE evalMode);

    void SetValidatorConfig(double intrabarMinQuality, double newBarMinQuality, double hardSpreadCutoff,
                            bool enableOFI, bool enableVPIN,
                            double baseSpreadATRRatio, double syntheticSpreadATRRatio,
                            double atrCrisisRatioThreshold, double atrCrisisRatioThresholdSynthetic,
                            double atrCrisisRatioThresholdVolatility, double atrCrisisRatioThresholdDefault);
};

SPostConsensusValidation CPostConsensusValidator::ValidateSignal(const string symbol,
                                                                 ENUM_TRADE_SIGNAL signal,
                                                                 double confidence,
                                                                 int confluence,
                                                                 ENUM_SIGNAL_EVAL_MODE evalMode,
                                                                 const SConsensusDecisionContext& ctx,
                                                                 ulong scanCycleId,
                                                                 const string corrId)
{
    SPostConsensusValidation result;
    result.tradeConfidence = confidence;
    result.qualityScore = ctx.directionalQuality;

    if(signal == TRADE_SIGNAL_NONE)
    {
        result.passed = false;
        result.vetoReason = "no_signal";
        return result;
    }

    if(!CheckHardSpreadCutoff(symbol, signal, confidence, confluence, scanCycleId, result, corrId))
        return result;

    bool exogenousPass = true;
    string exogenousReason = "";
    double atrValue = 0, atrLongValue = 0;
    bool atrReady = false, atrLongReady = false;

    if(!CheckExogenousFilters(symbol, evalMode, exogenousPass, exogenousReason,
                              atrValue, atrLongValue, atrReady, atrLongReady, result, signal, confidence))
    {
        result.passed = false;
        result.vetoReason = exogenousReason;
        return result;
    }

    // Quality gate: the threshold adapts to the consensus decision class
    double qualityThreshold = GetAdaptiveQualityThreshold(ctx, evalMode);

    if(ctx.directionalQuality < qualityThreshold)
    {
        result.passed = false;
        result.vetoReason = "insufficient_quality";
        result.qualityScore = ctx.directionalQuality;

        if(corrId != "")
        {
            CJsonLogger::LogSignal(symbol, signal, confidence, "VALIDATOR", corrId,
                "{\"event\":\"quality_gate_rejected\",\"class\":\"" + CStrategyStateReporter::ConsensusDecisionClassToString((ENUM_CONSENSUS_DECISION_CLASS)ctx.decisionClass) + "\",\"quality\":" + DoubleToString(ctx.directionalQuality, 3) + "\",\"threshold\":" + DoubleToString(qualityThreshold, 3) + "}");
        }
        // quality is sum(voter confidence x registration weight) / vote count, so it sits above the mean confidence
        // whenever weights exceed 1.0 (the default roster runs 1.0-2.0). conviction is that unweighted mean: the gap
        // between the two is how much of a pass the weight supplied rather than the measured signal.
        PrintFormat("[POST-CONSENSUS-FILTER] %s | filter=quality_gate | class=%s | signal=%s conf=%.2f | quality=%.3f threshold=%.3f | conviction=%.3f",
                    symbol, CStrategyStateReporter::ConsensusDecisionClassToString((ENUM_CONSENSUS_DECISION_CLASS)ctx.decisionClass),
                    EnumToString(signal), confidence, ctx.directionalQuality, qualityThreshold, ctx.convictionScore);
        return result;
    }

    string microstructureReason = "";
    if(m_enableOFIProxy &&
       !CheckOFIConfirmation(symbol, signal, confidence, scanCycleId, microstructureReason))
    {
        result.passed = false;
        result.vetoReason = microstructureReason;
        return result;
    }

    if(m_enableVPINFilter &&
       !CheckVPINFilter(symbol, signal, confidence, scanCycleId, microstructureReason))
    {
        result.passed = false;
        result.vetoReason = microstructureReason;
        return result;
    }

    // Full-margin circuit breaker and safe-mode kill zone are enforced at higher levels.

    result.passed = true;
    result.vetoReason = "";
    return result;
}

bool CPostConsensusValidator::CheckHardSpreadCutoff(const string symbol,
                                                    ENUM_TRADE_SIGNAL signal,
                                                    double confidence,
                                                    int confluence,
                                                    ulong scanCycleId,
                                                    SPostConsensusValidation &result,
                                                    const string corrId)
{
    double bid = SymbolInfoDouble(symbol, SYMBOL_BID);
    double ask = SymbolInfoDouble(symbol, SYMBOL_ASK);
    double point = SymbolInfoDouble(symbol, SYMBOL_POINT);

    if(!MathIsValidNumber(point) || point <= 0.0 ||
       !MathIsValidNumber(bid) || !MathIsValidNumber(ask) ||
       bid <= 0.0 || ask <= 0.0 || ask <= bid)
    {
        result.passed = false;
        result.vetoReason = "spread_unavailable";
        return false;
    }
    double spreadPts = (ask - bid) / point;

    if(spreadPts > m_hardSpreadCutoffPoints)
    {
        result.passed = false;
        result.vetoReason = "hard_spread_cutoff";
        result.spreadScore = spreadPts;

        if(CJsonLogger::IsEnabled())
        {
            string jsonData = "{\"filter\":\"hard_spread_cutoff\",\"signal\":\"" + EnumToString(signal) + "\",\"confidence\":" + DoubleToString(confidence, 2) + "\",\"spread_pts\":" + DoubleToString(spreadPts, 1) + "\",\"threshold\":" + DoubleToString(m_hardSpreadCutoffPoints, 1) + "\",\"confluence\":" + IntegerToString(confluence) + "}";
            CJsonLogger::LogWarning("SIGNAL-VALIDATOR", "Signal rejected: hard spread cutoff", "SIGNAL_REJECTED", symbol, corrId, jsonData);
        }

        PrintFormat("[POST-CONSENSUS-FILTER] %s | filter=hard_spread_cutoff | signal=%s conf=%.2f | spread_pts=%.1f threshold=%.1f",
                    symbol, EnumToString(signal), confidence, spreadPts, m_hardSpreadCutoffPoints);
        PrintFormat("[SIGNAL-REJECTED] cycle=%I64u | %s | reason=hard_spread_cutoff | spread_points=%.1f > %.1f | confluence=%d | conf=%.2f",
                    scanCycleId, symbol, spreadPts, m_hardSpreadCutoffPoints, confluence, confidence);
        return false;
    }

    result.spreadScore = spreadPts;
    return true;
}

bool CPostConsensusValidator::CheckExogenousFilters(const string symbol,
                                                    ENUM_SIGNAL_EVAL_MODE evalMode,
                                                    bool &exogenousPass,
                                                    string &exogenousReason,
                                                    double &atrValue,
                                                    double &atrLongValue,
                                                    bool &atrReady,
                                                    bool &atrLongReady,
                                                    SPostConsensusValidation &result,
                                                    ENUM_TRADE_SIGNAL signal,
                                                    double confidence)
{
    exogenousPass = true;
    exogenousReason = "";

    atrValue = GetATRDirect(symbol, 14, atrReady);
    atrLongValue = GetATRDirect(symbol, 50, atrLongReady);

    if(!atrReady || !atrLongReady ||
       !MathIsValidNumber(atrValue) || !MathIsValidNumber(atrLongValue) ||
       atrValue <= 1e-9 || atrLongValue <= 1e-9)
    {
        result.atrReady = false;
        exogenousPass = false;
        exogenousReason = "required ATR data unavailable";
        PrintFormat("[POST-CONSENSUS-FILTER] %s | filter=atr_readiness | VETO | signal=%s conf=%.2f",
                    symbol, EnumToString(signal), confidence);
        return false;
    }

    result.atrReady = true;
    result.atrValue = atrValue;
    result.atrLongValue = atrLongValue;
    double rawAtrRatio = atrValue / atrLongValue;
    result.atrRatio = rawAtrRatio;

    // Crisis gate: ATR14/ATR50 above the symbol ceiling vetoes
    double atrCrisisThreshold = GetATRCrisisThreshold(symbol);
    if(rawAtrRatio > atrCrisisThreshold)
    {
        exogenousPass = false;
        exogenousReason = StringFormat("ATR ratio crisis gate: %.3f > %.3f (ATR14 %.5f / ATR50 %.5f, raw %.3f)",
                                        result.atrRatio, atrCrisisThreshold, atrValue, atrLongValue, rawAtrRatio);
        PrintFormat("[POST-CONSENSUS-FILTER] %s | filter=atr_ratio | signal=%s conf=%.2f | %s",
                    symbol, EnumToString(signal), confidence, exogenousReason);
        // The caller vetoes on this return value only; exogenousPass is not read by it. Returning
        // true here made the configured crisis ceiling a log line that traded anyway.
        return false;
    }
    else if(result.atrRatio > 1.5)
    {
        // No lot consumer: the ATR-derived stop already widens with this ratio, so fixed-fractional
        // sizing shrinks the lot by roughly the same factor. Scaling it again here would double-count.
        PrintFormat("[RISK-VOL-GATE] %s | atr_ratio=%.3f | action=none(atr-scaled stop already shrinks the lot)",
                    symbol, result.atrRatio);
    }

    if(atrValue > 0)
    {
        double spreadScore = 0;
        bool isSynthetic = IsSyntheticSymbolForValidation(symbol);
        double effectiveSpreadATRRatio = isSynthetic ? m_syntheticSpreadATRRatio : m_baseSpreadATRRatio;

        CUnifiedSignalPipeline* pipeline = (m_src != NULL) ? m_src.GetPipelineConst() : NULL;
        if(pipeline != NULL)
        {
            if(!pipeline.ApplySpreadFilter(symbol, spreadScore, effectiveSpreadATRRatio, atrValue))
            {
                exogenousPass = false;
                exogenousReason = StringFormat("Spread too wide: spread/ATR=%.4f >= %.4f (ATR %.5f)",
                                                spreadScore, effectiveSpreadATRRatio, atrValue);
                PrintFormat("[POST-CONSENSUS-FILTER] %s | filter=spread_vs_atr | signal=%s conf=%.2f | %s",
                            symbol, EnumToString(signal), confidence, exogenousReason);
            }
        }
        else
        {
            double point = SymbolInfoDouble(symbol, SYMBOL_POINT);
            if(point <= 0.0) point = 0.00001;
            double bid = SymbolInfoDouble(symbol, SYMBOL_BID);
            double ask = SymbolInfoDouble(symbol, SYMBOL_ASK);
            double spread = (ask > 0.0 && bid > 0.0 && ask >= bid) ? (ask - bid) : 0.0;
            double maxSpread = atrValue * MathMax(0.01, effectiveSpreadATRRatio);
            if(spread > maxSpread)
            {
                exogenousPass = false;
                exogenousReason = StringFormat("Spread too wide: %.5f > %.5f (ATR %.5f)", spread, maxSpread, atrValue);
                PrintFormat("[POST-CONSENSUS-FILTER] %s | filter=spread_vs_atr | signal=%s conf=%.2f | %s",
                            symbol, EnumToString(signal), confidence, exogenousReason);
            }
        }

        result.spreadScore = spreadScore;
    }

    return exogenousPass;
}

bool CPostConsensusValidator::CheckOFIConfirmation(const string symbol,
                                                   ENUM_TRADE_SIGNAL signal,
                                                   double confidence,
                                                   ulong scanCycleId,
                                                   string &reason)
{
    reason = "";
    COrderFlowImbalanceEngine* ofiEngine = (m_src != NULL) ? m_src.GetOFIEngineConst() : NULL;

    if(ofiEngine == NULL)
    {
        reason = "ofi_unavailable";
        PrintFormat("[POST-CONSENSUS-FILTER] %s | filter=ofi_readiness | VETO | enabled OFI engine unavailable", symbol);
        return false;
    }

    if(!ofiEngine.IsWarmedUp())
    {
        reason = "ofi_not_ready";
        PrintFormat("[POST-CONSENSUS-FILTER] %s | filter=ofi_readiness | VETO | enabled OFI engine is not warmed up", symbol);
        return false;
    }

    ENUM_TRADE_SIGNAL ofiSignal = ofiEngine.GetSignal();

    if(ofiSignal == TRADE_SIGNAL_NONE)
    {
        return true;
    }

    if(ofiSignal != signal)
    {
        double ofiValue = ofiEngine.GetOFI();
        if(MathAbs(ofiValue) >= 1.0)
        {
            reason = "ofi_contradiction";
            PrintFormat("[POST-CONSENSUS-FILTER] %s | filter=ofi_contradiction | signal=%s conf=%.2f | ofi=%s ofi_z=%.2f",
                        symbol, EnumToString(signal), confidence, EnumToString(ofiSignal), ofiValue);
            PrintFormat("[SIGNAL-REJECTED] cycle=%I64u | %s | reason=ofi_contradiction | consensus=%s ofi=%s ofi_z=%.2f | conf=%.2f",
                        scanCycleId, symbol, EnumToString(signal), EnumToString(ofiSignal), ofiValue, confidence);
            return false;
        }
        PrintFormat("[POST-CONSENSUS-FILTER] %s | filter=ofi_mild_contradiction_allowed | signal=%s conf=%.2f | ofi=%s ofi_z=%.2f",
                    symbol, EnumToString(signal), confidence, EnumToString(ofiSignal), ofiValue);
    }

    return true;
}

bool CPostConsensusValidator::CheckVPINFilter(const string symbol,
                                              ENUM_TRADE_SIGNAL signal,
                                              double confidence,
                                              ulong scanCycleId,
                                              string &reason)
{
    reason = "";
    CVPINFilter* vpinFilter = (m_src != NULL) ? m_src.GetVPINFilterConst() : NULL;
    if(vpinFilter == NULL || !vpinFilter.IsWarmedUp())
    {
        reason = "vpin_unavailable";
        PrintFormat("[POST-CONSENSUS-FILTER] %s | filter=vpin_readiness | VETO | enabled VPIN filter has no warmed-up measurement", symbol);
        return false;
    }

    double vpinValue = vpinFilter.GetVPIN();
    double mult = vpinFilter.GetPositionSizeMultiplier();
    ENUM_VPIN_TOXICITY regime = vpinFilter.GetToxicityRegime();

    // EXTREME is the filter's own documented kill level (InpVPINExtremeThreshold, default 0.70)
    // and the thresholds here come from the filter rather than the literals this function used
    // to compare against, which sat above the configured EXTREME line and never fired.
    if(vpinFilter.ShouldBlockNewPositions())
    {
        reason = "vpin_toxicity";
        PrintFormat("[POST-CONSENSUS-FILTER] %s | filter=vpin_extreme | VETO | signal=%s conf=%.2f | VPIN=%.3f >= extreme=%.3f | size_mult=%.3f | new positions blocked until toxicity drops below the threshold",
                    symbol, EnumToString(signal), confidence, vpinValue,
                    vpinFilter.GetExtremeThreshold(), mult);
        return false;
    }

    if(regime >= VPIN_TOXICITY_MEDIUM)
    {
        PrintFormat("[POST-CONSENSUS-FILTER] %s | filter=vpin_toxic | regime=%s | signal=%s conf=%.2f | VPIN=%.3f | size_mult=%.3f (CVPINLotModifier applies it)",
                    symbol, EnumToString(regime), EnumToString(signal), confidence, vpinValue, mult);
        return true;
    }

    return true;
}

double CPostConsensusValidator::GetATRDirect(const string symbol, int period, bool &ready)
{
    ready = false;
    CIndicatorManager* indManager = CIndicatorManager::Instance();
    if(indManager == NULL) return 0;

    ENUM_TIMEFRAMES tf = Period();
    if(tf == PERIOD_CURRENT || tf == 0) tf = PERIOD_M15;

    int handle = indManager.GetATRHandle(symbol, tf, period);
    if(handle == INVALID_HANDLE) return 0;

    double buffer[];
    ArraySetAsSeries(buffer, true);
    if(CopyBuffer(handle, 0, 0, 1, buffer) > 0)
    {
        double atrValue = buffer[0];
        if(atrValue > 0.0 && MathIsValidNumber(atrValue))
        {
            ready = true;
            return atrValue;
        }
    }
    return 0;
}

double CPostConsensusValidator::GetATRCrisisThreshold(const string symbol)
{
    CMultiAssetProfiler* profiler = (m_src != NULL) ? m_src.GetMultiAssetProfilerConst() : NULL;
    if(profiler != NULL)
    {
        SAssetProfile profile = profiler.GetProfile(symbol);
        if(profile.assetClass == ASSET_DERIV_VOLATILITY)
            return m_atrCrisisRatioThresholdVolatility;
        if(IsSyntheticAssetClass(profile.assetClass))
            return m_atrCrisisRatioThresholdSynthetic;
        return m_atrCrisisRatioThresholdDefault;
    }
    if(StringFind(symbol, "Volatility") >= 0)
        return m_atrCrisisRatioThresholdVolatility;
    if(IsSyntheticSymbolForValidation(symbol))
        return m_atrCrisisRatioThresholdSynthetic;
    return m_atrCrisisRatioThresholdDefault;
}

bool CPostConsensusValidator::IsSyntheticSymbolForValidation(const string symbol)
{
    CMultiAssetProfiler* profiler = (m_src != NULL) ? m_src.GetMultiAssetProfilerConst() : NULL;
    if(profiler != NULL)
    {
        SAssetProfile profile = profiler.GetProfile(symbol);
        return IsSyntheticAssetClass(profile.assetClass);
    }

    // No profiler: synthetic classification falls back to symbol name patterns
    return (StringFind(symbol, "Volatility") >= 0 || StringFind(symbol, "Crash") >= 0 ||
            StringFind(symbol, "Boom") >= 0 || StringFind(symbol, "Jump") >= 0 ||
            StringFind(symbol, "Step") >= 0 || StringFind(symbol, "DEX") >= 0 ||
            StringFind(symbol, "Range") >= 0 || StringFind(symbol, "Gain") >= 0 ||
            StringFind(symbol, "Pain") >= 0 || StringFind(symbol, "Flip") >= 0);
}

double CPostConsensusValidator::GetAdaptiveQualityThreshold(const SConsensusDecisionContext& ctx,
                                                            ENUM_SIGNAL_EVAL_MODE evalMode)
{
    double baseThreshold = (evalMode == EVAL_MODE_INTRABAR)
        ? m_validatorIntrabarMinQuality
        : m_validatorNewBarMinQuality;

    // The effective floor adapts to the consensus decision class; anything
    // unrecognised keeps the configured validator thresholds.
    ENUM_CONSENSUS_DECISION_CLASS decisionClass = (ENUM_CONSENSUS_DECISION_CLASS)ctx.decisionClass;

    switch(decisionClass)
    {
        // The class discount applies to the configured floor. Deriving it from ctx.directionalQuality
        // made the comparison self-referential: 0.9*q is always below q, so those two arms could only
        // ever reject below the hard-coded constants and InpValidator*MinQuality was inert for them.
        case CONSENSUS_DECISION_FULL_QUORUM:
            return MathMax(0.40, baseThreshold * 0.9);

        case CONSENSUS_DECISION_SPARSE_INTRABAR:
            return MathMax(0.45, baseThreshold * 0.85);

        case CONSENSUS_DECISION_MARGINAL_ADMIT:
            return 0.65;

        case CONSENSUS_DECISION_SOLO_FALLBACK:
            return (evalMode == EVAL_MODE_INTRABAR) ? 0.70 : 0.65;

        default:
            return baseThreshold;
    }
}

void CPostConsensusValidator::SetValidatorConfig(double intrabarMinQuality,
                                                 double newBarMinQuality,
                                                 double hardSpreadCutoff,
                                                 bool enableOFI,
                                                 bool enableVPIN,
                                                 double baseSpreadATRRatio,
                                                 double syntheticSpreadATRRatio,
                                                 double atrCrisisRatioThreshold,
                                                 double atrCrisisRatioThresholdSynthetic,
                                                 double atrCrisisRatioThresholdVolatility,
                                                 double atrCrisisRatioThresholdDefault)
{
    m_validatorIntrabarMinQuality = MathMax(0.0, MathMin(1.0, intrabarMinQuality));
    m_validatorNewBarMinQuality = MathMax(0.0, MathMin(1.0, newBarMinQuality));
    // [BUGFIX] Floor of 1000 pts keeps a stale/small config from disarming the cutoff; larger settings pass through.
    m_hardSpreadCutoffPoints = MathMax(hardSpreadCutoff, 1000.0);
    m_enableOFIProxy = enableOFI;
    m_enableVPINFilter = enableVPIN;
    m_baseSpreadATRRatio = baseSpreadATRRatio;
    m_syntheticSpreadATRRatio = syntheticSpreadATRRatio;
    m_atrCrisisRatioThreshold = atrCrisisRatioThreshold;
    m_atrCrisisRatioThresholdSynthetic = atrCrisisRatioThresholdSynthetic;
    m_atrCrisisRatioThresholdVolatility = atrCrisisRatioThresholdVolatility;
    m_atrCrisisRatioThresholdDefault = atrCrisisRatioThresholdDefault;
}

#endif // POST_CONSENSUS_VALIDATOR_MQH

