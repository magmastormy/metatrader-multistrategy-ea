// Owns the EA's trade-approval hot path: CUnifiedRiskManager::ValidateTradeRequest -> CRiskValidationPipeline::Run
// MQL5 has no pointers to structs, so m_config is a local copy refreshed at every public entry point;
// nothing in this class writes to it.
// Owner value members arrive as non-owning pointers; owner-private state (daily risk usage, per-symbol budgets
// and risk overrides, trading-day key) is reached through IRiskPipelineHost and never cloned here.
// The order of the gates below IS the veto order: each gate returns before the next one runs.
#ifndef CORE_RISK_RISK_VALIDATION_PIPELINE_MQH
#define CORE_RISK_RISK_VALIDATION_PIPELINE_MQH

#include "../Utils/Enums.mqh"
#include "../Utils/ErrorHandling.mqh"
#include "../Utils/JsonLogger.mqh"
#include "../Utils/RiskMath.mqh"
#include "../Processing/DerivAssetProfiler.mqh"
#include "PortfolioRiskManager.mqh"
#include "VirtualPosition.mqh"
#include "RiskClusterCodec.mqh"
#include "RiskValidationStats.mqh"
#include "RiskClusterBudget.mqh"
#include "RiskOpposingConflictGuard.mqh"
#include "RiskCircuitBreaker.mqh"
#include "RiskMarginHealth.mqh"
#include "RiskTieredCorrelation.mqh"
#include "../Utils/MagicRange.mqh"

// All percent fields in SUnifiedRiskConfig use the 0-100 scale (1.0 = 1%), never 0-1 fractions.
struct SUnifiedRiskConfig
{
    double baseRiskPerTradePercent;
    double minRiskPerTradePercent;
    double maxRiskPerTradePercent;
    double maxDailyRiskPercent;
    double maxPortfolioRiskPercent;
    double correlationThreshold;        // 0-1 scale (not a risk percent)
    double correlationReduceThreshold;  // 0-1 scale (not a risk percent)
    double correlationBlockThreshold;   // 0-1 scale (not a risk percent)
    int maxPositionsSameBase;
    int maxPositionsTotal;       // Total EA-owned position cap (0 = unchecked)
    int maxPositionsPerSymbol;   // Per-symbol EA-owned position cap (0 = unchecked)
    int maxFamilyPositions;      // Per-family EA-owned position cap (0 = unchecked; pipeline falls back to legacy defaults when unset)
    double drawdownWarningPercent;
    double drawdownCriticalPercent;
    double dailyLossLimitPercent;
    double minLotRiskMultiplier;        // Max risk multiplier when rounding up to broker min lot (e.g., 2.0 = 2x)
    bool allowMinLotRoundUp;            // InpAllowMinLotRoundUp: when false a sub-minimum lot is refused, never widened
    bool scaleLotToSymbolBudget;        // Opt-in: shrink a lot to its remaining symbol budget before refusing it
    int adaptationMinTrades;
    bool enableAdaptiveSizing;
    bool enableAuditLogging;
    string auditLogFile;
    double minAccountBalance;           // Crisis limit (Item 19): minimum account balance to allow trading
};

struct STradeValidationRequest
{
    string symbol;
    ENUM_ORDER_TYPE orderType;
    double lotSize;                   // Requested lot size
    double stopLossPips;
    double takeProfitPips;
    double confidence;                // Signal confidence (0-1)
    string strategy;
    string reasoning;
    string strategyRole;
    string strategyCluster;
    string clusterCode;               // T/R/S/N
    string contributorContext;
    datetime requestTime;

    STradeValidationRequest() :
        symbol(""),
        orderType(ORDER_TYPE_BUY),
        lotSize(0.0),
        stopLossPips(0.0),
        takeProfitPips(0.0),
        confidence(0.0),
        strategy(""),
        reasoning(""),
        strategyRole(""),
        strategyCluster(""),
        clusterCode(""),
        contributorContext(""),
        requestTime(0)
    {}
};

// Call-back surface the pipeline needs from its owner (CUnifiedRiskManager); every entry is an owner method.
// pure-virtual (= 0) turns a signature mismatch into a compile error instead of a silent behaviour change.
class IRiskPipelineHost
{
public:
    virtual ~IRiskPipelineHost() {}

    virtual bool   IsInitialized() const = 0;
    virtual void   CopyRiskConfig(SUnifiedRiskConfig &outConfig) const = 0;

    virtual bool   CheckDailyLossLimit() = 0;
    virtual bool   CheckDrawdownCircuitBreaker() = 0;
    // Margin ladder's entry hold, measured outside the pipeline on MARGIN_HEALTH_POLL_MS. Distinct from the drawdown
    // breaker: this one is lifted by the next margin poll, not by the drawdown-graded auto-recovery.
    virtual bool   IsMarginEntriesHeld() const = 0;
    virtual void   CheckAndResetDailyLimits() = 0;
    virtual double GetEffectiveDailyRiskUsedPercent(const double additionalRiskPercent) = 0;
    virtual SDrawdownState GetDrawdownState() = 0;

    virtual double GetEffectiveMaxDrawdown(const string symbol) const = 0;
    virtual double GetEffectiveRiskPerTrade(const string symbol) const = 0;

    virtual bool   ReserveVirtualPosition(const string ownerTag,
                                          const STradeValidationRequest &request,
                                          const double riskPercent) = 0;
    virtual void   ReleaseVirtualPosition(const string ownerTag) = 0;
    virtual void   UpdateVirtualPositionRisk(const string ownerTag, const double lotSize, const double riskPercent) = 0;

    virtual bool   IsSymbolBudgetAvailable(const string symbol, const double riskPct, const string ownerTag = "") = 0;
    virtual double GetSymbolRiskAllocation(const string symbol) = 0;
    virtual double GetSymbolUsedRisk(const string symbol, const string ownerTag = "") = 0;

    virtual bool   IsSymbolDataValid(const string symbolParam) = 0;
    virtual bool   CheckAccountTradingPermissions(void) = 0;
    virtual double CalculateTradeRisk(const string symbolParam,
                                      const double lotSize,
                                      const double stopLossPips) const = 0;
    virtual double EstimatePositionRiskPercent(const ulong ticket) const = 0;
    virtual void   LogValidationResult(const STradeValidationRequest &request,
                                       const SValidationResult &result) = 0;
    virtual void   UpdatePerformanceMetrics(const ulong startTime) = 0;
};

// The 7-step pre-trade gate behind CUnifiedRiskManager::ValidateTradeRequest; every entry passes it.
class CRiskValidationPipeline
{
private:
    IRiskPipelineHost*          m_host;

    //--- NON-OWNING: the owner's value members; it constructs/destroys them, this class only uses them.
    CRiskCircuitBreaker*        m_circuitBreaker;
    CVirtualPositionBook*       m_virtualPositionBook;
    CPortfolioRiskManager*      m_portfolioRiskManager;
    CRiskTieredCorrelation*     m_tieredCorrelation;
    CRiskClusterBudget*         m_clusterBudget;
    CRiskMarginHealth*          m_marginHealth;
    CRiskOpposingConflictGuard* m_opposingGuard;
    CRiskValidationStats*       m_validationStats;
    CDerivAssetProfiler*        m_derivAssetProfiler;

    SUnifiedRiskConfig          m_config;

    //--- Owner scalars mirrored here; the owner push-syncs them from the same setters that mutate them
    //--- (SetEAMagicNumber and ConfigureClusterGovernance both call back here).
    long                        m_eaMagicNumber;           // SetEAMagicNumber / Initialize
    double                      m_emergencyRiskOverride;   // immutable after construction (5.0)
    bool                        m_clusterGovernanceEnabled;
    bool                        m_clusterMutexEnabled;
    int                         m_maxConcurrentPerCluster;
    double                      m_maxClusterRiskPercent;

    void SyncConfig()
    {
        if(CheckPointer(m_host) != POINTER_INVALID)
            m_host.CopyRiskConfig(m_config);
    }

    //--- IsWired gates every collaborator this class holds, so a new pointer must land in both places.
    bool IsWired() const
    {
        return (CheckPointer(m_host)                 != POINTER_INVALID &&
                CheckPointer(m_circuitBreaker)       != POINTER_INVALID &&
                CheckPointer(m_virtualPositionBook)  != POINTER_INVALID &&
                CheckPointer(m_portfolioRiskManager) != POINTER_INVALID &&
                CheckPointer(m_tieredCorrelation)    != POINTER_INVALID &&
                CheckPointer(m_clusterBudget)        != POINTER_INVALID &&
                CheckPointer(m_marginHealth)         != POINTER_INVALID &&
                CheckPointer(m_opposingGuard)        != POINTER_INVALID &&
                CheckPointer(m_validationStats)      != POINTER_INVALID &&
                CheckPointer(m_derivAssetProfiler)   != POINTER_INVALID);
    }

public:
// Zero init only; wiring happens in Initialize(), which the owner calls from its constructor and its Initialize().
    CRiskValidationPipeline() :
        m_host(NULL),
        m_circuitBreaker(NULL),
        m_virtualPositionBook(NULL),
        m_portfolioRiskManager(NULL),
        m_tieredCorrelation(NULL),
        m_clusterBudget(NULL),
        m_marginHealth(NULL),
        m_opposingGuard(NULL),
        m_validationStats(NULL),
        m_derivAssetProfiler(NULL),
        m_eaMagicNumber(0),
        m_emergencyRiskOverride(5.0),
        m_clusterGovernanceEnabled(true),
        m_clusterMutexEnabled(true),
        m_maxConcurrentPerCluster(5),
        m_maxClusterRiskPercent(5.0)
    {
        ZeroMemory(m_config);
    }

    ~CRiskValidationPipeline()
    {
        // Empty by design: every stored pointer is NON-OWNING.
    }

    void Initialize(IRiskPipelineHost*          host,
                    CRiskCircuitBreaker*        circuitBreaker,
                    CVirtualPositionBook*       virtualPositionBook,
                    CPortfolioRiskManager*      portfolioRiskManager,
                    CRiskTieredCorrelation*     tieredCorrelation,
                    CRiskClusterBudget*         clusterBudget,
                    CRiskMarginHealth*          marginHealth,
                    CRiskOpposingConflictGuard* opposingGuard,
                    CRiskValidationStats*       validationStats,
                    CDerivAssetProfiler*        derivAssetProfiler,
                    const long                  eaMagicNumber,
                    const double                emergencyRiskOverride,
                    const bool                  clusterGovernanceEnabled,
                    const bool                  clusterMutexEnabled,
                    const int                   maxConcurrentPerCluster,
                    const double                maxClusterRiskPercent)
    {
        m_host                     = host;
        m_circuitBreaker           = circuitBreaker;
        m_virtualPositionBook      = virtualPositionBook;
        m_portfolioRiskManager     = portfolioRiskManager;
        m_tieredCorrelation        = tieredCorrelation;
        m_clusterBudget            = clusterBudget;
        m_marginHealth             = marginHealth;
        m_opposingGuard            = opposingGuard;
        m_validationStats          = validationStats;
        m_derivAssetProfiler       = derivAssetProfiler;
        m_eaMagicNumber            = eaMagicNumber;
        m_emergencyRiskOverride    = emergencyRiskOverride;
        m_clusterGovernanceEnabled = clusterGovernanceEnabled;
        m_clusterMutexEnabled      = clusterMutexEnabled;
        m_maxConcurrentPerCluster  = maxConcurrentPerCluster;
        m_maxClusterRiskPercent    = maxClusterRiskPercent;

        SyncConfig();
    }

    void SetEAMagicNumber(const long magic) { m_eaMagicNumber = magic; }

    void SetClusterGovernance(const bool enabled,
                              const int maxConcurrentPerCluster,
                              const double maxClusterRiskPercent,
                              const bool enableMutex)
    {
        m_clusterGovernanceEnabled = enabled;
        m_clusterMutexEnabled      = enableMutex;
        m_maxConcurrentPerCluster  = maxConcurrentPerCluster;
        m_maxClusterRiskPercent    = maxClusterRiskPercent;
    }

    // reserveBudget=false: answer the gates without claiming risk headroom. A caller that only asks "would this
    // be allowed?" (a strategy's pre-signal poll) must not reserve, because no send follows on that lot.
    SValidationResult Run(const STradeValidationRequest &request,
                          const string phaseTag = "runtime",
                          const string corrId = "",
                          const bool reserveBudget = true);

    // Validation body; Run() wraps it for timing and approve/reject counts.
    SValidationResult RunInternal(const STradeValidationRequest &request,
                          const string phaseTag = "runtime",
                          const string corrId = "",
                          const bool reserveBudget = true);

    bool ValidateBasicParameters(const STradeValidationRequest &request, string &message);
    bool ValidateRiskLimits(const STradeValidationRequest &request, string &message, double &riskPercent);
    bool ValidatePortfolioRisk(const STradeValidationRequest &request, const double tradeRiskPercent, string &message,
                               const string ownReservationOwnerTag = "");
    // Item 15: one shared exposure check used by every entry route (consensus, ATR scalp, spike hunter,
    // fast scalp). Validates per-symbol count, total EA-owned position count and total risk percent
    // against configured caps without counting this candidate's provisional reservation twice.
    bool ValidateExposure(const STradeValidationRequest &request, const double tradeRiskPercent, string &message,
                          const string ownReservationOwnerTag = "");
    bool ApplySymbolBudgetLotCap(const STradeValidationRequest &request,
                                 SValidationResult &result,
                                 const string ownReservationOwnerTag,
                                 const string phaseTag,
                                 const string corrId,
                                 string &message);
    bool ValidateClusterGovernance(const STradeValidationRequest &request, const double tradeRiskPercent, string &message);
    bool ValidateCorrelationLimits(const STradeValidationRequest &request, string &message, double &correlationRisk);
    bool ValidateMarginRequirements(const STradeValidationRequest &request, string &message);
    bool ValidateAccountHealth(const STradeValidationRequest &request, string &message);
};

    SValidationResult CRiskValidationPipeline::Run(const STradeValidationRequest &request,
                          const string phaseTag,
                          const string corrId,
                          const bool reserveBudget)
    {
        ulong validationStartUs = GetMicrosecondCount();
        SValidationResult result = RunInternal(request, phaseTag, corrId, reserveBudget);
        if(result.approved)
            m_validationStats.RecordApproval();
        else
            m_validationStats.RecordRejection();
        m_host.UpdatePerformanceMetrics(validationStartUs);
        return result;
    }

    SValidationResult CRiskValidationPipeline::RunInternal(const STradeValidationRequest &request,
                                               const string phaseTag,
                                               const string corrId,
                                               const bool reserveBudget)
    {
    SyncConfig();

    if(corrId != "")
        CJsonLogger::SetCorrelationId(corrId);

    SValidationResult result;
    ZeroMemory(result);
    result.approved = false;
    result.adjustedLotSize = request.lotSize;
    result.severity = ERROR_LEVEL_ERROR;

    // Fail-closed: this returns before any collaborator is read (the owner wires them in its constructor body,
    // WireValidationPipeline). Caveat: the Run() wrapper still touches m_validationStats and m_host on this path.
    if(!IsWired())
    {
        result.message = "Unified risk manager is not initialized";
        CJsonLogger::LogRiskEvent("RiskGate", request.symbol, "NOT_INITIALIZED",
            "Unified risk manager is not initialized", 0.0, 0.0, corrId);
        CJsonLogger::ClearCorrelationId();
        return result;
    }

    if(!m_host.IsInitialized())
    {
        result.message = "Unified risk manager is not initialized";
        CJsonLogger::LogRiskEvent("RiskGate", request.symbol, "NOT_INITIALIZED", 
            "Unified risk manager is not initialized", 0.0, 0.0, corrId);
        CJsonLogger::ClearCorrelationId();
        return result;
    }

    if(!m_host.CheckDailyLossLimit())
    {
        result.message = StringFormat("Trading halted: Daily loss limit of %.1f%% exceeded", m_config.dailyLossLimitPercent);
        result.severity = ERROR_LEVEL_CRITICAL;
        CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "DAILY_LOSS_LIMIT",
            StringFormat("Daily loss limit %.1f%% exceeded", m_config.dailyLossLimitPercent),
            m_config.dailyLossLimitPercent, 0.0, corrId);
        CJsonLogger::ClearCorrelationId();
        return result;
    }

    if(!m_host.CheckDrawdownCircuitBreaker())
    {
        result.message = "Trading paused: Drawdown circuit breaker activated";
        result.severity = ERROR_LEVEL_CRITICAL;
        CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "DRAWDOWN_CIRCUIT_BREAKER",
            StringFormat("Drawdown %.2f%% triggered circuit breaker", m_circuitBreaker.GetMaxDrawdownFromPeak()),
            m_circuitBreaker.GetMaxDrawdownFromPeak(), 0.0, corrId);
        CJsonLogger::ClearCorrelationId();
        return result;
    }

    // Margin ladder hold, measured on the runtime cadence. Printed here rather than only in the monitor because the
    // refusal and the entry it refuses belong in the same place, and the level is read live instead of restated.
    if(m_host.IsMarginEntriesHeld())
    {
        double marginLevel = AccountInfoDouble(ACCOUNT_MARGIN_LEVEL);
        result.message = StringFormat("Trading paused: account margin level %.1f%% is below 200%%", marginLevel);
        result.severity = ERROR_LEVEL_CRITICAL;
        PrintFormat("[RISK-MARGIN] %s | entry refused | marginLevel=%.1f%% | margin=%.2f equity=%.2f",
                    request.symbol, marginLevel, AccountInfoDouble(ACCOUNT_MARGIN), AccountInfoDouble(ACCOUNT_EQUITY));
        CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "MARGIN_HEALTH_HOLD",
            StringFormat("Margin level %.1f%% below 200%%", marginLevel), marginLevel, 200.0, corrId);
        CJsonLogger::ClearCorrelationId();
        return result;
    }

    // The ceiling is this symbol's asset-class drawdown limit (SAssetProfile.maxDrawdownPercent: Forex 10,
    // Metals 12, Deriv volatility 10, Step 8) and it rejects before the global breaker only while tighter than
    // drawdownCriticalPercent; a looser override is never reached here. The measured quantity is the ACCOUNT-wide
    // peak drawdown, so unrelated positions' losses can halt this entry below InpMaxDrawdown - both numbers print.
    double familyMaxDD = m_host.GetEffectiveMaxDrawdown(request.symbol);
    if(familyMaxDD < m_config.drawdownCriticalPercent && m_circuitBreaker.GetMaxDrawdownFromPeak() >= familyMaxDD)
    {
        result.message = StringFormat("Account drawdown %.2f%% reached the %.1f%% asset-class ceiling for %s",
                                      m_circuitBreaker.GetMaxDrawdownFromPeak(), familyMaxDD, request.symbol);
        result.severity = ERROR_LEVEL_WARNING;
        PrintFormat("[RISK-ASSET-DD] %s | accountDD=%.2f%% >= ceiling=%.1f%% | criticalLimit=%.1f%% | entry refused",
                    request.symbol, m_circuitBreaker.GetMaxDrawdownFromPeak(), familyMaxDD,
                    m_config.drawdownCriticalPercent);
        CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "FAMILY_DRAWDOWN_LIMIT",
            StringFormat("Family DD=%.2f%% >= family limit=%.1f%%", m_circuitBreaker.GetMaxDrawdownFromPeak(), familyMaxDD),
            m_circuitBreaker.GetMaxDrawdownFromPeak(), familyMaxDD, corrId);
        CJsonLogger::ClearCorrelationId();
        return result;
    }

    m_host.CheckAndResetDailyLimits();

    double reservedRisk = m_virtualPositionBook.GetReservedRiskPercent();
    double openExposureRisk = m_portfolioRiskManager.GetPortfolioRisk();
    double effectiveDailyRisk = m_host.GetEffectiveDailyRiskUsedPercent(reservedRisk);
    if(effectiveDailyRisk >= m_config.maxDailyRiskPercent)
    {
        result.message = StringFormat("Daily risk budget exhausted: %.2f%% / %.2f%%",
                                      effectiveDailyRisk, m_config.maxDailyRiskPercent);
        result.severity = ERROR_LEVEL_WARNING;
        CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "DAILY_BUDGET_EXHAUSTED",
            StringFormat("Effective daily risk %.2f%% >= limit %.2f%%", effectiveDailyRisk, m_config.maxDailyRiskPercent),
            effectiveDailyRisk, m_config.maxDailyRiskPercent, corrId);
        CJsonLogger::ClearCorrelationId();
        return result;
    }

    if(m_virtualPositionBook.HasOpposingReservation(request.symbol, request.orderType))
    {
        result.message = StringFormat("Virtual reservation conflict on %s (opposing candidate already reserved)",
                                      request.symbol);
        result.severity = ERROR_LEVEL_WARNING;
        CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "VIRTUAL_RESERVATION_CONFLICT",
            "Opposing candidate already reserved", 0.0, 0.0, corrId);
        CJsonLogger::ClearCorrelationId();
        return result;
    }

    // Reserve before the gates so the trade counts toward portfolio risk; released on rejection, kept on approval.
    // Reserve() refuses riskPercent<=0 and lotSize<=0, hence the provisional risk, re-synced by UpdateVirtualPositionRisk().
    // Skipping the reserve cannot change this call's answer: the book is read before this line, and both the
    // portfolio test and the daily projection add this candidate's risk outright instead of via the book.
    int preValidationReservations = m_virtualPositionBook.GetReservationCount();
    double provTradeRisk = m_host.CalculateTradeRisk(request.symbol, request.lotSize, request.stopLossPips);
    double provDenom = CRiskMath::GetRiskDenominator();
    double provisionalRiskPct = (provTradeRisk > 0.0 && provDenom > 0.0) ? (provTradeRisk / provDenom) * 100.0 : 0.0;
    string virtualOwnerTag = StringFormat("%s_%s_%s_%lld", request.symbol, phaseTag,
                                          EnumToString(request.orderType), GetMicrosecondCount());
    bool virtualReserved = reserveBudget && (provisionalRiskPct > 0.0) &&
                           m_host.ReserveVirtualPosition(virtualOwnerTag, request, provisionalRiskPct);

    string validationMessage = "";
    if(!ValidateBasicParameters(request, validationMessage))
    {
        result.message = "Basic validation failed: " + validationMessage;
        result.severity = ERROR_LEVEL_ERROR;
        if(virtualReserved) m_host.ReleaseVirtualPosition(virtualOwnerTag);
        CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "BASIC_VALIDATION_FAILED",
            validationMessage, 0.0, 0.0, corrId);
        m_host.LogValidationResult(request, result);
        CJsonLogger::ClearCorrelationId();
        return result;
    }
    
    double tradeRisk = 0.0;
    if(!ValidateRiskLimits(request, validationMessage, tradeRisk))
    {
        result.message = "Risk limit validation failed: " + validationMessage;
        result.riskPercent = tradeRisk;
        result.severity = ERROR_LEVEL_ERROR;
        if(virtualReserved) m_host.ReleaseVirtualPosition(virtualOwnerTag);
        CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "RISK_LIMITS_FAILED",
            validationMessage, tradeRisk, 0.0, corrId);
        m_host.LogValidationResult(request, result);
        CJsonLogger::ClearCorrelationId();
        return result;
    }
    result.riskPercent = tradeRisk;
    
    if(!ValidatePortfolioRisk(request, tradeRisk, validationMessage, virtualReserved ? virtualOwnerTag : ""))
    {
        result.message = "Portfolio risk validation failed: " + validationMessage;
        result.severity = ERROR_LEVEL_ERROR;
        if(virtualReserved) m_host.ReleaseVirtualPosition(virtualOwnerTag);
        CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "PORTFOLIO_RISK_FAILED",
            validationMessage, tradeRisk, 0.0, corrId);
        m_host.LogValidationResult(request, result);
        CJsonLogger::ClearCorrelationId();
        return result;
    }

    // Item 15: shared exposure check - per-symbol count, total EA-owned position count and total
    // risk percent against configured caps. Runs for every entry route (consensus, ATR scalp,
    // spike hunter, fast scalp) because all of them pass through RunInternal().
    if(!ValidateExposure(request, tradeRisk, validationMessage, virtualReserved ? virtualOwnerTag : ""))
    {
        result.message = "Exposure validation failed: " + validationMessage;
        result.severity = ERROR_LEVEL_WARNING;
        if(virtualReserved) m_host.ReleaseVirtualPosition(virtualOwnerTag);
        CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "EXPOSURE_CAP",
            validationMessage, tradeRisk, 0.0, corrId);
        m_host.LogValidationResult(request, result);
        CJsonLogger::ClearCorrelationId();
        return result;
    }

    if(!ValidateClusterGovernance(request, tradeRisk, validationMessage))
    {
        result.message = "Cluster governance validation failed: " + validationMessage;
        result.severity = ERROR_LEVEL_WARNING;
        if(virtualReserved) m_host.ReleaseVirtualPosition(virtualOwnerTag);
        CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "CLUSTER_GOVERNANCE_FAILED",
            validationMessage, tradeRisk, 0.0, corrId);
        m_host.LogValidationResult(request, result);
        CJsonLogger::ClearCorrelationId();
        return result;
    }
    
    double correlationRisk = 0.0;
    if(!ValidateCorrelationLimits(request, validationMessage, correlationRisk))
    {
        result.message = "Correlation validation failed: " + validationMessage;
        result.correlationRisk = correlationRisk;
        result.severity = ERROR_LEVEL_WARNING;
        if(virtualReserved) m_host.ReleaseVirtualPosition(virtualOwnerTag);
        CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "CORRELATION_LIMITS_FAILED",
            validationMessage, correlationRisk, 0.0, corrId);
        m_host.LogValidationResult(request, result);
        CJsonLogger::ClearCorrelationId();
        return result;
    }
    result.correlationRisk = correlationRisk;
    
    if(!ValidateMarginRequirements(request, validationMessage))
    {
        result.message = "Margin validation failed: " + validationMessage;
        result.severity = ERROR_LEVEL_ERROR;
        if(virtualReserved) m_host.ReleaseVirtualPosition(virtualOwnerTag);
        CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "MARGIN_REQUIREMENTS_FAILED",
            validationMessage, 0.0, 0.0, corrId);
        m_host.LogValidationResult(request, result);
        CJsonLogger::ClearCorrelationId();
        return result;
    }
    
    if(!ValidateAccountHealth(request, validationMessage))
    {
        result.message = "Account health validation failed: " + validationMessage;
        result.severity = ERROR_LEVEL_CRITICAL;
        if(virtualReserved) m_host.ReleaseVirtualPosition(virtualOwnerTag);
        CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "ACCOUNT_HEALTH_FAILED",
            validationMessage, 0.0, 0.0, corrId);
        m_host.LogValidationResult(request, result);
        CJsonLogger::ClearCorrelationId();
        return result;
    }
    
    // approved=true here is provisional: the lot floor / symbol budget / portfolio / family / correlation /
    // daily-risk / CVaR gates below can still reject. Approval bookkeeping runs again at the final exit.
    result.approved = true;
    result.message = "Trade request approved";
    result.portfolioRisk = openExposureRisk + reservedRisk + MathMax(0.0, tradeRisk);
    result.severity = ERROR_LEVEL_INFO;

    // Lot floor: a sub-SYMBOL_VOLUME_MIN lot is clamped UP to the minimum (CPositionSizer::NormalizeVolume behaviour, not
    // CTradeMgrPricing's 0.0-and-refuse), riskPercent scaled by that ratio, and only while the ratio <= minLotRiskMultiplier
    // and the operator has allowed the round-up at all.
    double brokerMinLot = SymbolInfoDouble(request.symbol, SYMBOL_VOLUME_MIN);
    if(brokerMinLot <= 0.0) brokerMinLot = 0.01;
    if(result.adjustedLotSize > 0.0 && result.adjustedLotSize < brokerMinLot)
    {
        double riskRatio = brokerMinLot / result.adjustedLotSize;
        if(!m_config.allowMinLotRoundUp)
        {
            result.approved = false;
            result.message = StringFormat("Lot %.3f below broker minimum %.3f and InpAllowMinLotRoundUp is false.",
                                          result.adjustedLotSize, brokerMinLot);
            result.severity = ERROR_LEVEL_WARNING;
            PrintFormat("[RISK-GATE-REJECT] %s | reason=lot_below_min_roundup_disabled | lot=%.3f | min_lot=%.3f | uplift=%.1fx | phase=%s",
                        request.symbol, result.adjustedLotSize, brokerMinLot, riskRatio, phaseTag);
            CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "LOT_BELOW_MIN_ROUNDUP_DISABLED",
                StringFormat("Lot %.3f < min %.3f, round-up refused by the operator", result.adjustedLotSize, brokerMinLot),
                riskRatio, brokerMinLot, corrId);
            CJsonLogger::ClearCorrelationId();
            if(virtualReserved) m_host.ReleaseVirtualPosition(virtualOwnerTag);
            return result;
        }
        else if(riskRatio <= m_config.minLotRiskMultiplier)
        {
            PrintFormat("[RISK-LOT-FLOOR] %s | Adjusted %.3f -> %.3f (broker min, risk %.1fx <= %.1fx cap)",
                        request.symbol, result.adjustedLotSize, brokerMinLot, riskRatio, m_config.minLotRiskMultiplier);
            result.adjustedLotSize = brokerMinLot;
            if(result.riskPercent > 0.0)
                result.riskPercent *= riskRatio;
        }
        else
        {
            result.approved = false;
            result.message = StringFormat("Lot below minimum: %.3f < %.3f. Risk at min lot (%.1fx) exceeds %.1fx cap.",
                                          result.adjustedLotSize, brokerMinLot, riskRatio, m_config.minLotRiskMultiplier);
            result.severity = ERROR_LEVEL_WARNING;
            PrintFormat("[RISK-LOT-FLOOR] %s | REJECTED: %.3f < %.3f, risk %.1fx > %.1fx cap",
                        request.symbol, result.adjustedLotSize, brokerMinLot, riskRatio, m_config.minLotRiskMultiplier);
            PrintFormat("[RISK-GATE-REJECT] %s | reason=lot_floor_risk_cap | lot=%.3f | min_lot=%.3f | risk_ratio=%.1f | cap=%.1f | phase=%s",
                        request.symbol, result.adjustedLotSize, brokerMinLot, riskRatio, m_config.minLotRiskMultiplier, phaseTag);
            CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "LOT_FLOOR_RISK_CAP",
                StringFormat("Lot %.3f < min %.3f, risk ratio %.1fx > cap %.1fx", result.adjustedLotSize, brokerMinLot, riskRatio, m_config.minLotRiskMultiplier),
                riskRatio, m_config.minLotRiskMultiplier, corrId);
            CJsonLogger::ClearCorrelationId();
            if(virtualReserved) m_host.ReleaseVirtualPosition(virtualOwnerTag);
            return result;
        }
    }

    // The historic symbol-budget path was binary: a candidate over its allocation was discarded even when
    // a smaller broker-valid lot would fit. This optional path makes the existing allocation bind on size.
    // It runs after the broker-minimum policy so it never launders an under-minimum request into a full lot.
    if(!ApplySymbolBudgetLotCap(request, result,
                                virtualReserved ? virtualOwnerTag : "",
                                phaseTag, corrId, validationMessage))
    {
        result.approved = false;
        result.severity = ERROR_LEVEL_WARNING;
        result.message = "Symbol budget lot cap failed: " + validationMessage;
        PrintFormat("[RISK-GATE-REJECT] %s | reason=symbol_budget_lot_cap | %s | phase=%s",
                    request.symbol, validationMessage, phaseTag);
        CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "SYMBOL_BUDGET_LOT_CAP",
            validationMessage, result.riskPercent, result.adjustedLotSize, corrId);
        CJsonLogger::ClearCorrelationId();
        if(virtualReserved) m_host.ReleaseVirtualPosition(virtualOwnerTag);
        return result;
    }
    tradeRisk = result.riskPercent;
    // Remaining gates read the reservation. Replace its provisional request with the capped value before
    // they do, otherwise a scaled order would still consume the original candidate's virtual risk.
    if(virtualReserved && result.riskPercent > 0.0 && result.adjustedLotSize > 0.0)
        m_host.UpdateVirtualPositionRisk(virtualOwnerTag, result.adjustedLotSize, result.riskPercent);

    if(result.riskPercent > 0.0 &&
       !m_host.IsSymbolBudgetAvailable(request.symbol, result.riskPercent, virtualReserved ? virtualOwnerTag : ""))
    {
        double allocation = m_host.GetSymbolRiskAllocation(request.symbol);
        double used = m_host.GetSymbolUsedRisk(request.symbol, virtualReserved ? virtualOwnerTag : "");

        // Cold-start bypass: with no open positions and no prior reservations the per-symbol allocation is ignored.
        // The portfolio gate below shares this same condition, so on a cold start nothing caps total risk.
        int openPositionCount = 0;
        for(int i = 0; i < PositionsTotal(); i++)
        {
            ulong ticket = PositionGetTicket(i);
            if(ticket <= 0 || !PositionSelectByTicket(ticket)) continue;
            if(IsMagicOwned(PositionGetInteger(POSITION_MAGIC)))
                openPositionCount++;
        }
        // Snapshot taken before this trade's own reservation, so it cannot disable the bypass.
        int virtualReservationCount = preValidationReservations;
        bool isColdStart = (openPositionCount == 0 && virtualReservationCount == 0);

        if(isColdStart && result.riskPercent <= m_host.GetEffectiveRiskPerTrade(request.symbol))
        {
            PrintFormat("[RISK-SYMBOL-BUDGET] Bootstrap bypass | %s | used=%.2f%% + new=%.2f%% > alloc=%.2f%% (cold start, per-trade risk OK)",
                        request.symbol, used, result.riskPercent, allocation);
        }
        else
        {
            result.approved = false;
            result.message = StringFormat("Symbol risk budget exhausted for %s: used=%.2f%% + %.2f%% > alloc=%.2f%%",
                                          request.symbol, used, result.riskPercent, allocation);
            result.severity = ERROR_LEVEL_WARNING;
            PrintFormat("[RISK-SYMBOL-BUDGET] REJECTED | %s | used=%.2f%% + new=%.2f%% > alloc=%.2f%%",
                        request.symbol, used, result.riskPercent, allocation);
            PrintFormat("[RISK-GATE-REJECT] %s | reason=symbol_budget_exhausted | used=%.2f%% + new=%.2f%% > alloc=%.2f%% | phase=%s",
                        request.symbol, used, result.riskPercent, allocation, phaseTag);
            CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "SYMBOL_BUDGET_EXHAUSTED",
                StringFormat("Used %.2f%% + new %.2f%% > alloc %.2f%%", used, result.riskPercent, allocation),
                used + result.riskPercent, allocation, corrId);
            CJsonLogger::ClearCorrelationId();
            if(virtualReserved) m_host.ReleaseVirtualPosition(virtualOwnerTag);
            return result;
        }
    }

    double otherReservedRisk = m_virtualPositionBook.GetReservedRiskPercentExcludingOwner(virtualReserved ? virtualOwnerTag : "");
    double projectedPortfolioRisk = openExposureRisk + otherReservedRisk + MathMax(0.0, result.riskPercent);
    if(projectedPortfolioRisk > m_config.maxPortfolioRiskPercent)
    {
        result.approved = false;
        result.severity = ERROR_LEVEL_WARNING;
        result.message = StringFormat("Portfolio risk limit would be exceeded (%s): %.2f%% + %.2f%% > %.2f%%",
                                      phaseTag, openExposureRisk + otherReservedRisk, result.riskPercent, m_config.maxPortfolioRiskPercent);
        PrintFormat("[RISK-GATE-REJECT] %s | reason=portfolio_risk_exceeded | open=%.2f%% + reserved=%.2f%% + new=%.2f%% > limit=%.2f%% | phase=%s",
                    request.symbol, openExposureRisk, otherReservedRisk, result.riskPercent, m_config.maxPortfolioRiskPercent, phaseTag);
        CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "PORTFOLIO_RISK_EXCEEDED",
            StringFormat("Open %.2f%% + other reserved %.2f%% + new %.2f%% > limit %.2f%%", openExposureRisk, otherReservedRisk, result.riskPercent, m_config.maxPortfolioRiskPercent),
            openExposureRisk + otherReservedRisk + result.riskPercent, m_config.maxPortfolioRiskPercent, corrId);
        CJsonLogger::ClearCorrelationId();
        m_host.ReleaseVirtualPosition(virtualOwnerTag);
        return result;
    }

    // Per-family position cap: 2 for crash/boom, step, jump and hybrid, 3 otherwise. DetectFamily answers
    // DERIV_UNKNOWN for every name that is not a Deriv synthetic, so counting it as a family capped the whole
    // non-Deriv half of the universe at 3 positions together - EURUSD, GBPUSD, USDJPY, AUDUSD, XAUUSD and BTCUSD
    // on the default list - while InpMaxPositionsPerSymbol = 5 and InpMaxPositionsTotal = 15 allow more. Those
    // caps already govern those symbols; this bucket only means "the same synthetic family".
        ENUM_DERIV_FAMILY reqFamily = m_derivAssetProfiler.DetectFamily(request.symbol);
        if(reqFamily != DERIV_UNKNOWN)
        {
            int familyPositionCount = 0;
            int totalPositions = PositionsTotal();
        
            for(int i = 0; i < totalPositions; i++)
            {
                ulong ticket = PositionGetTicket(i);
                if(ticket <= 0) continue;
                if(!IsMagicOwned(PositionGetInteger(POSITION_MAGIC))) continue;
                string posSymbol = PositionGetString(POSITION_SYMBOL);
                ENUM_DERIV_FAMILY posFamily = m_derivAssetProfiler.DetectFamily(posSymbol);
                if(posFamily == reqFamily)
                    familyPositionCount++;
            }

            int maxFamilyPositions = m_config.maxFamilyPositions;
            if(maxFamilyPositions <= 0)
            {
                // unconfigured: keep legacy hard-coded defaults (crash/boom/step/jump/hybrid = 2, other = 3)
                switch(reqFamily)
                {
                    case DERIV_CRASH_BOOM:
                    case DERIV_STEP:
                    case DERIV_JUMP:
                    case DERIV_HYBRID:
                        maxFamilyPositions = 2;
                        break;
                    default:
                        maxFamilyPositions = 3;
                        break;
                }
            }

            if(familyPositionCount >= maxFamilyPositions)
                        {
                            result.approved = false;
                            result.severity = ERROR_LEVEL_WARNING;
                            result.message = StringFormat("Family position limit reached: %d/%d positions in same family",
                                                          familyPositionCount, maxFamilyPositions);
                            PrintFormat("[RISK-FAMILY-POS] %s | family=%s | positions=%d/%d | entry refused",
                                        request.symbol, EnumToString(reqFamily), familyPositionCount, maxFamilyPositions);
                            CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "FAMILY_POSITION_LIMIT",
                                StringFormat("Family %s positions %d/%d", EnumToString(reqFamily), familyPositionCount, maxFamilyPositions),
                                (double)familyPositionCount, (double)maxFamilyPositions, corrId);
                            CJsonLogger::ClearCorrelationId();
                            m_host.ReleaseVirtualPosition(virtualOwnerTag);
                            return result;
                        }
        }

    if(m_config.correlationBlockThreshold > 0.0 || m_config.correlationReduceThreshold > 0.0)
    {
        double maxCorrelation = 0.0;
        int totalPositions = PositionsTotal();
        for(int i = 0; i < totalPositions; i++)
        {
            ulong ticket = PositionGetTicket(i);
            if(ticket <= 0) continue;
            if(!IsMagicOwned(PositionGetInteger(POSITION_MAGIC))) continue;
            string posSymbol = PositionGetString(POSITION_SYMBOL);
            if(posSymbol == request.symbol) continue;
            double corr = m_tieredCorrelation.GetSymbolCorrelation(request.symbol, posSymbol);
            if(corr > maxCorrelation)
                maxCorrelation = corr;
        }

                // BLOCK tier uses >=, and maxCorrelation starts at 0.0, so a 0.0 block threshold would veto every
                // candidate; EAOrchestrator pins correlationBlockThreshold to 0.7.
                if(maxCorrelation >= m_config.correlationBlockThreshold)
                {
                    result.approved = false;
                    result.severity = ERROR_LEVEL_WARNING;
                    result.message = StringFormat("Correlation BLOCK: %.2f >= %.2f for %s",
                                                  maxCorrelation, m_config.correlationBlockThreshold, request.symbol);
                    CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "CORRELATION_BLOCK",
                        StringFormat("Correlation %.2f >= threshold %.2f", maxCorrelation, m_config.correlationBlockThreshold),
                        maxCorrelation, m_config.correlationBlockThreshold, corrId);
                    CJsonLogger::ClearCorrelationId();
                    m_host.ReleaseVirtualPosition(virtualOwnerTag);
                    return result;
                }

        // REDUCE tier: lot scaled by a factor clamped to [0.25, 1.0].
        if(maxCorrelation >= m_config.correlationReduceThreshold)
        {
            double denom = m_config.correlationBlockThreshold - m_config.correlationReduceThreshold;
            if(denom <= 0.001) denom = 0.001;
            double reduceFactor = 1.0 - ((maxCorrelation - m_config.correlationReduceThreshold) / denom);
            reduceFactor = MathMax(0.25, MathMin(1.0, reduceFactor));
            double originalLot = result.adjustedLotSize;
            // Align to the symbol's volume step: blind 2dp rounding gave 0.001-step symbols
            // off-step lots, which the broker then rejected as invalid volume.
            double volStep = SymbolInfoDouble(request.symbol, SYMBOL_VOLUME_STEP);
            if(volStep > 0.0)
            {
                long wholeSteps = (long)MathFloor((result.adjustedLotSize * reduceFactor) / volStep + 1e-9);
                result.adjustedLotSize = NormalizeDouble(wholeSteps * volStep, 8);
            }
            else
                result.adjustedLotSize = NormalizeDouble(result.adjustedLotSize * reduceFactor, 2);

            // A min-lot position cannot be reduced: the step floor lands on 0.0 and every consumer
            // adopts adjustedLotSize only when > 0.0, so approving here traded the full lot with the
            // correlation discount silently gone. Refuse instead.
            double corrMinLot = SymbolInfoDouble(request.symbol, SYMBOL_VOLUME_MIN);
            if(result.adjustedLotSize < corrMinLot)
            {
                result.approved = false;
                result.severity = ERROR_LEVEL_WARNING;
                result.message = StringFormat("Correlation %.2f needs lot cut to %.3f, below broker min %.3f",
                                              maxCorrelation, result.adjustedLotSize, corrMinLot);
                if(virtualReserved) m_host.ReleaseVirtualPosition(virtualOwnerTag);
                PrintFormat("[RISK-GATE-REJECT] %s | reason=correlation_reduce_below_min_lot | corr=%.2f | lot=%.3f->%.3f | min=%.3f",
                            request.symbol, maxCorrelation, originalLot, result.adjustedLotSize, corrMinLot);
                CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "CORRELATION_REDUCE_BELOW_MIN_LOT",
                    StringFormat("Correlation reduce | corr=%.2f | factor=%.2f | lot %.2f->%.2f < min %.2f",
                        maxCorrelation, reduceFactor, originalLot, result.adjustedLotSize, corrMinLot),
                    maxCorrelation, reduceFactor, corrId);
                CJsonLogger::ClearCorrelationId();
                return result;
            }

            result.requiresAdjustment = true;
            CJsonLogger::LogInfo("RiskGateReduce",
                StringFormat("Correlation reduce | corr=%.2f | factor=%.2f | lot %.2f->%.2f",
                    maxCorrelation, reduceFactor, originalLot, result.adjustedLotSize), corrId);
        }
    }

    // Recompute riskPercent after any lot change through host.CalculateTradeRisk (stopLossPips are SYMBOL_POINT
    // units, not point*10 pips) over CRiskMath::GetRiskDenominator, which is min(balance, equity).
    if(result.requiresAdjustment && result.adjustedLotSize > 0.0 && result.adjustedLotSize != request.lotSize)
    {
        double tradeRiskReduced = m_host.CalculateTradeRisk(request.symbol, result.adjustedLotSize, request.stopLossPips);
        double riskDenom = CRiskMath::GetRiskDenominator();
        if(tradeRiskReduced > 0.0 && riskDenom > 0.0)
            result.riskPercent = (tradeRiskReduced / riskDenom) * 100.0;
    }

    // The margin gate above priced request.lotSize, and the lot floor at :548 can have raised it since. Re-check on the
    // lot the candidate actually ships, so a round-up to the broker minimum cannot be approved on margin never verified.
    if(result.adjustedLotSize > request.lotSize)
    {
        STradeValidationRequest finalLotRequest = request;
        finalLotRequest.lotSize = result.adjustedLotSize;
        string finalLotMarginMessage = "";
        if(!ValidateMarginRequirements(finalLotRequest, finalLotMarginMessage))
        {
            result.approved = false;
            result.severity = ERROR_LEVEL_WARNING;
            result.message = StringFormat("Margin insufficient at the raised minimum lot: %s", finalLotMarginMessage);
            PrintFormat("[RISK-GATE-REJECT] %s | reason=lot_floor_margin | lot=%.3f -> %.3f | %s",
                        request.symbol, request.lotSize, result.adjustedLotSize, finalLotMarginMessage);
            CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "LOT_FLOOR_MARGIN",
                finalLotMarginMessage, result.adjustedLotSize, request.lotSize, corrId);
            CJsonLogger::ClearCorrelationId();
            if(virtualReserved) m_host.ReleaseVirtualPosition(virtualOwnerTag);
            return result;
        }
    }

    double projectedDailyRisk = m_host.GetEffectiveDailyRiskUsedPercent(reservedRisk + MathMax(0.0, result.riskPercent));
    // >= and not >: GetEffectiveDailyRiskUsedPercent clamps its answer to maxDailyRiskPercent, so a
    // strict comparison could never hold and this post-adjustment projection never refused a trade.
    // The pre-approval budget gate above uses the same >= against the same clamped value.
        if(projectedDailyRisk >= m_config.maxDailyRiskPercent)
        {
            result.approved = false;
            result.severity = ERROR_LEVEL_WARNING;
            result.message = StringFormat("Daily risk limit would be exceeded (%s): %.2f%% + %.2f%% >= %.2f%%",
                                          phaseTag, effectiveDailyRisk, result.riskPercent, m_config.maxDailyRiskPercent);
            PrintFormat("[RISK-DAILY-LIMIT] %s | reason=daily_risk_would_exceed | phase=%s | effective=%.2f%% + new=%.2f%% >= limit=%.2f%% | lot=%.4f",
                        request.symbol, phaseTag, effectiveDailyRisk, result.riskPercent,
                        m_config.maxDailyRiskPercent, result.adjustedLotSize);
            CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "DAILY_RISK_WOULD_EXCEED",
                StringFormat("Effective %.2f%% + new %.2f%% > limit %.2f%%", effectiveDailyRisk, result.riskPercent, m_config.maxDailyRiskPercent),
                projectedDailyRisk, m_config.maxDailyRiskPercent, corrId);
            CJsonLogger::ClearCorrelationId();
            m_host.ReleaseVirtualPosition(virtualOwnerTag);
            return result;
        }

    // CVaR tail gate: IsCVaRLimitExceeded takes a FRACTION (m_cvarMaxRisk 0.10 = 10%), hence the /100 here, and it
    // fails open below 20 equity-curve samples.
    if(m_portfolioRiskManager.IsCVaRLimitExceeded(MathMax(0.0, result.riskPercent) / 100.0))
    {
        result.approved = false;
        result.severity = ERROR_LEVEL_WARNING;
        result.message = StringFormat("CVaR tail-risk limit exceeded (%s): worst-case equity loss + %.2f%% trade risk above cap",
                                      phaseTag, result.riskPercent);
        CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "CVAR_TAIL_RISK",
            "Worst-tail equity-curve loss + proposed trade risk exceeds CVaR cap",
            MathAbs(m_portfolioRiskManager.GetCurrentCVaR()), result.riskPercent / 100.0, corrId);
        CJsonLogger::ClearCorrelationId();
        PrintFormat("[RISK-GATE-REJECT] %s | reason=cvar_tail_risk | risk=%.2f%% | phase=%s",
                    request.symbol, result.riskPercent, phaseTag);
        if(virtualReserved) m_host.ReleaseVirtualPosition(virtualOwnerTag);
        return result;
    }

    // Sync the reservation to the final lot and risk so post-approval budget checks see real exposure, not the
    // provisional estimate, and so the fill can discharge the pending risk instead of double-counting it.
    if(virtualReserved && result.riskPercent > 0.0 && result.adjustedLotSize > 0.0)
        m_host.UpdateVirtualPositionRisk(virtualOwnerTag, result.adjustedLotSize, result.riskPercent);

    result.approved = true;
    result.message = "Trade request approved";
    result.virtualReservationOwnerTag = virtualReserved ? virtualOwnerTag : "";
    result.portfolioRisk = openExposureRisk + otherReservedRisk + MathMax(0.0, result.riskPercent);
    result.severity = ERROR_LEVEL_INFO;

    CJsonLogger::LogRiskEvent("RiskGateApprove", request.symbol, "APPROVED",
        StringFormat("riskPercent=%.2f portfolioRisk=%.2f lot=%.2f", result.riskPercent, result.portfolioRisk, result.adjustedLotSize),
        result.riskPercent, result.adjustedLotSize, corrId);

    m_host.LogValidationResult(request, result);

    CJsonLogger::ClearCorrelationId();
    return result;
}

// Scale an over-budget candidate to the largest volume that the symbol's remaining allocation can fund.
// This deliberately keeps the admission decision separate from the lot decision: a cap below the broker
// minimum still refuses the trade rather than re-expanding it through the min-lot policy.
bool CRiskValidationPipeline::ApplySymbolBudgetLotCap(const STradeValidationRequest &request,
                                                       SValidationResult &result,
                                                       const string ownReservationOwnerTag,
                                                       const string phaseTag,
                                                       const string corrId,
                                                       string &message)
{
    if(!IsWired())
    {
        message = "Risk validation pipeline is not wired";
        return false;
    }
    SyncConfig();

    if(!m_config.scaleLotToSymbolBudget || result.riskPercent <= 0.0 || result.adjustedLotSize <= 0.0)
        return true;

    const double allocation = m_host.GetSymbolRiskAllocation(request.symbol);
    const double used = m_host.GetSymbolUsedRisk(request.symbol, ownReservationOwnerTag);
    const double remainingRisk = allocation - used;
    const double epsilon = 0.000001;

    if(result.riskPercent <= remainingRisk + epsilon)
        return true;

    if(remainingRisk <= epsilon)
    {
        message = StringFormat("%s has no remaining symbol budget: allocation=%.3f%% used=%.3f%%",
                               request.symbol, allocation, used);
        PrintFormat("[RISK-SYMBOL-BUDGET] REJECTED | %s | scale=true | allocation=%.3f%% used=%.3f%% remaining=%.3f%%",
                    request.symbol, allocation, used, remainingRisk);
        return false;
    }

    double minLot = SymbolInfoDouble(request.symbol, SYMBOL_VOLUME_MIN);
    if(minLot <= 0.0) minLot = 0.01;
    double step = SymbolInfoDouble(request.symbol, SYMBOL_VOLUME_STEP);
    if(step <= 0.0) step = minLot;

    const double originalLot = result.adjustedLotSize;
    const double originalRisk = result.riskPercent;
    const double rawCappedLot = originalLot * (remainingRisk / originalRisk);
    long wholeSteps = (long)MathFloor(rawCappedLot / step + 1e-9);
    double cappedLot = NormalizeDouble(wholeSteps * step, 8);

    if(cappedLot < minLot - epsilon)
    {
        message = StringFormat("%s remaining budget %.3f%% can fund only %.4f lots, below broker minimum %.4f",
                               request.symbol, remainingRisk, cappedLot, minLot);
        PrintFormat("[RISK-SYMBOL-BUDGET] REJECTED | %s | scale=true | lot=%.4f -> %.4f below min=%.4f | remaining=%.3f%% | phase=%s",
                    request.symbol, originalLot, cappedLot, minLot, remainingRisk, phaseTag);
        return false;
    }

    const double riskDenominator = CRiskMath::GetRiskDenominator();
    if(riskDenominator <= 0.0)
    {
        message = "Risk denominator is unavailable while applying symbol budget lot cap";
        return false;
    }

    double cappedMoneyRisk = m_host.CalculateTradeRisk(request.symbol, cappedLot, request.stopLossPips);
    double cappedRisk = (cappedMoneyRisk > 0.0) ? (cappedMoneyRisk / riskDenominator) * 100.0 : 0.0;

    // Risk is linear in volume for the supported contract specification, but calculate it again after
    // rounding and step down once if floating-point dust leaves it over the budget.
    if(cappedRisk > remainingRisk + epsilon)
    {
        wholeSteps--;
        cappedLot = NormalizeDouble(wholeSteps * step, 8);
        if(cappedLot < minLot - epsilon)
        {
            message = StringFormat("%s remaining budget %.3f%% cannot fund its broker minimum %.4f lots",
                                   request.symbol, remainingRisk, minLot);
            PrintFormat("[RISK-SYMBOL-BUDGET] REJECTED | %s | scale=true | rounded cap fell below min=%.4f | remaining=%.3f%% | phase=%s",
                        request.symbol, minLot, remainingRisk, phaseTag);
            return false;
        }
        cappedMoneyRisk = m_host.CalculateTradeRisk(request.symbol, cappedLot, request.stopLossPips);
        cappedRisk = (cappedMoneyRisk > 0.0) ? (cappedMoneyRisk / riskDenominator) * 100.0 : 0.0;
    }

    if(cappedRisk <= 0.0 || cappedRisk > remainingRisk + epsilon)
    {
        message = StringFormat("%s could not normalize a lot inside %.3f%% remaining symbol budget",
                               request.symbol, remainingRisk);
        return false;
    }

    result.adjustedLotSize = cappedLot;
    result.riskPercent = cappedRisk;
    result.requiresAdjustment = true;
    message = "";
    PrintFormat("[RISK-SYMBOL-BUDGET] SCALED | %s | lot=%.4f->%.4f | risk=%.3f%%->%.3f%% | allocation=%.3f%% used=%.3f%% remaining=%.3f%% | phase=%s",
                request.symbol, originalLot, cappedLot, originalRisk, cappedRisk,
                allocation, used, remainingRisk, phaseTag);
    CJsonLogger::LogRiskEvent("RiskGateReduce", request.symbol, "SYMBOL_BUDGET_LOT_SCALED",
        StringFormat("Lot %.4f->%.4f; risk %.3f%%->%.3f%% inside %.3f%% remaining budget",
            originalLot, cappedLot, originalRisk, cappedRisk, remainingRisk),
        originalRisk, cappedRisk, corrId);
    return true;
}

bool CRiskValidationPipeline::ValidateBasicParameters(const STradeValidationRequest &request, string &message)
{
    if(!IsWired())
    {
        message = "Risk validation pipeline is not wired";
        return false;
    }
    SyncConfig();

    if(StringLen(request.symbol) == 0)
    {
        message = "Empty symbol";
        return false;
    }
    
    if(!m_host.IsSymbolDataValid(request.symbol))
    {
        message = "Invalid symbol data for " + request.symbol;
        return false;
    }
    
    if(request.lotSize <= 0)
    {
        message = "Invalid lot size: " + DoubleToString(request.lotSize, 3);
        return false;
    }
    
    double maxLot = SymbolInfoDouble(request.symbol, SYMBOL_VOLUME_MAX);

    if(maxLot > 0.0 && request.lotSize > maxLot)
    {
        message = StringFormat("Lot %.4f exceeds broker max %.4f for %s", request.lotSize, maxLot, request.symbol);
        return false;
    }
    
    if(request.stopLossPips <= 0)
    {
        PrintFormat("[RISK-GATE] Rejected %s %s: Missing stop loss (strategy=%s, SL=%.1f pips)",
                    request.symbol, EnumToString(request.orderType), request.strategy, request.stopLossPips);
        message = "Invalid stop loss: " + DoubleToString(request.stopLossPips, 1) + " pips";
        return false;
    }
    
    if(request.orderType != ORDER_TYPE_BUY && request.orderType != ORDER_TYPE_SELL)
    {
        message = "Invalid order type: " + EnumToString(request.orderType);
        return false;
    }
    
    if(!m_host.CheckAccountTradingPermissions())
    {
        message = "Trading not allowed";
        return false;
    }
    
    return true;
}

bool CRiskValidationPipeline::ValidateRiskLimits(const STradeValidationRequest &request, string &message, double &riskPercent)
{
    if(!IsWired())
    {
        message = "Risk validation pipeline is not wired";
        return false;
    }
    SyncConfig();

    double tradeRisk = m_host.CalculateTradeRisk(request.symbol, request.lotSize, request.stopLossPips);
    
    if(!MathIsValidNumber(tradeRisk) || tradeRisk <= 0)
    {
        message = "Unable to calculate trade risk";
        return false;
    }
    
    // riskPercent is currency risk as a 0-100 percent of CRiskMath::GetRiskDenominator = min(balance, equity).
    double riskDenominator = CRiskMath::GetRiskDenominator();
    
    if(!MathIsValidNumber(riskDenominator) || riskDenominator <= 0.0)
    {
        message = "Invalid account risk denominator";
        return false;
    }
    
    riskPercent = (tradeRisk / riskDenominator) * 100.0;  // fraction -> 0-100 % scale
    
    double maxRiskPerTrade = m_host.GetEffectiveRiskPerTrade(request.symbol);
    if(!MathIsValidNumber(maxRiskPerTrade) || maxRiskPerTrade <= 0.0)
    {
        message = "Invalid effective per-trade risk limit";
        return false;
    }

    if(!MathIsValidNumber(riskPercent) || riskPercent > maxRiskPerTrade)
    {
        message = StringFormat("Risk %.2f%% exceeds maximum %.2f%%", riskPercent, maxRiskPerTrade);
        return false;
    }
    
    if(m_emergencyRiskOverride > 0.0 && riskPercent > m_emergencyRiskOverride)
    {
        message = StringFormat("Emergency risk override exceeded: %.2f%% > %.2f%%", riskPercent, m_emergencyRiskOverride);
        return false;
    }
    
    return true;
}

bool CRiskValidationPipeline::ValidatePortfolioRisk(const STradeValidationRequest &request, const double tradeRiskPercent,
                                                     string &message, const string ownReservationOwnerTag)
{
    if(!IsWired())
    {
        message = "Risk validation pipeline is not wired";
        return false;
    }
    SyncConfig();

    CPortfolioRiskManager* manager = m_portfolioRiskManager;
    
    if(CheckPointer(manager) == POINTER_INVALID)
    {
        message = "Portfolio risk manager not available";
        return false;
    }
    
    if(m_portfolioRiskManager.HasUnprotectedPositions())
    {
        message = "Open position without protective stop-loss detected";
        return false;
    }
    
    // The book already holds this candidate; exclude its reservation by owner identity before adding final risk.
    double openExposureRisk = m_portfolioRiskManager.GetPortfolioRisk();
    double reservedRisk = m_virtualPositionBook.GetReservedRiskPercentExcludingOwner(ownReservationOwnerTag);
    double currentRisk = openExposureRisk + reservedRisk;
    double totalRisk = currentRisk + tradeRiskPercent;
    
    if(totalRisk > m_config.maxPortfolioRiskPercent)
    {
        message = StringFormat("Total portfolio risk %.2f%% would exceed maximum %.2f%%", totalRisk, m_config.maxPortfolioRiskPercent);
        return false;
    }
    
    // The request's own stop goes with it. Without the third argument the manager re-priced the same
    // lot at 1.5 x ATR(14) of the chart timeframe - a different stop from the one the lot was sized
    // on - so a lot sized for 1% on the strategy's stop was re-read as 14-15% and refused
    // ("New Total 14.26% > Max 12.00%" with 0.09% of real exposure open, 2026-11-13 demo journal).
    if(!m_portfolioRiskManager.IsTradeAllowed(request.symbol, request.lotSize, MathMax(0.0, request.stopLossPips)))
    {
        string portfolioReason = "";  // no block-reason accessor on the manager yet, so the generic message stands
        message = (portfolioReason != "") ? portfolioReason : "Trade blocked by portfolio risk manager";
        return false;
    }
    
    return true;
}

// Item 15: shared exposure check used by every entry route. Validates per-symbol count,
// total EA-owned position count and total risk percent against configured caps.
// Per-symbol counting uses CPortfolioRiskManager::GetPositionsOnSymbol() which already
// filters by IsMagicOwned() (Core/Utils/MagicRange.mqh). Total counting applies the same
// magic filter so positions from other EAs or manual trades are not counted against this EA's caps.
bool CRiskValidationPipeline::ValidateExposure(const STradeValidationRequest &request,
                                                const double tradeRiskPercent,
                                                string &message,
                                                const string ownReservationOwnerTag)
{
    if(!IsWired())
    {
        message = "Risk validation pipeline is not wired";
        return false;
    }
    SyncConfig();

    //--- Per-symbol position count (EA-owned open positions plus other in-flight reservations)
    if(m_config.maxPositionsPerSymbol > 0)
    {
        int openPositionsOnSymbol = m_portfolioRiskManager.GetPositionsOnSymbol(request.symbol);
        int reservedPositionsOnSymbol = m_virtualPositionBook.GetReservedPositionsOnSymbol(request.symbol,
                                                                                             ownReservationOwnerTag);
        int positionsOnSymbol = openPositionsOnSymbol + reservedPositionsOnSymbol;
        if(positionsOnSymbol >= m_config.maxPositionsPerSymbol)
        {
            message = StringFormat("Per-symbol position cap reached: %d open + %d reserved / %d on %s",
                                   openPositionsOnSymbol, reservedPositionsOnSymbol,
                                   m_config.maxPositionsPerSymbol, request.symbol);
            PrintFormat("[RISK-EXPOSURE] %s | open=%d reserved=%d cap=%d | entry refused",
                        request.symbol, openPositionsOnSymbol, reservedPositionsOnSymbol,
                        m_config.maxPositionsPerSymbol);
            CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "PER_SYMBOL_CAP",
                StringFormat("Per-symbol cap open=%d reserved=%d cap=%d on %s",
                             openPositionsOnSymbol, reservedPositionsOnSymbol,
                             m_config.maxPositionsPerSymbol, request.symbol),
                (double)positionsOnSymbol, (double)m_config.maxPositionsPerSymbol, "");
            return false;
        }
    }

    //--- Total EA-owned open positions plus other in-flight reservations
    if(m_config.maxPositionsTotal > 0)
    {
        int openPositions = 0;
        for(int i = 0; i < PositionsTotal(); i++)
        {
            ulong ticket = PositionGetTicket(i);
            if(ticket <= 0 || !PositionSelectByTicket(ticket)) continue;
            if(IsMagicOwned(PositionGetInteger(POSITION_MAGIC)))
                openPositions++;
        }
        int reservedPositions = m_virtualPositionBook.GetReservedPositionCountExcludingOwner(ownReservationOwnerTag);
        int totalPositions = openPositions + reservedPositions;
        if(totalPositions >= m_config.maxPositionsTotal)
        {
            message = StringFormat("Total position cap reached: %d open + %d reserved / %d EA-owned entries",
                                   openPositions, reservedPositions, m_config.maxPositionsTotal);
            PrintFormat("[RISK-EXPOSURE] total_count open=%d reserved=%d cap=%d | entry refused",
                        openPositions, reservedPositions, m_config.maxPositionsTotal);
            CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "TOTAL_POSITION_CAP",
                StringFormat("Total cap open=%d reserved=%d cap=%d",
                             openPositions, reservedPositions, m_config.maxPositionsTotal),
                (double)totalPositions, (double)m_config.maxPositionsTotal, "");
            return false;
        }
    }

    //--- Total risk percent (open exposure + other reservations + this trade)
    double openExposureRisk = m_portfolioRiskManager.GetPortfolioRisk();
    double reservedRisk = m_virtualPositionBook.GetReservedRiskPercentExcludingOwner(ownReservationOwnerTag);
    double totalRisk = openExposureRisk + reservedRisk + MathMax(0.0, tradeRiskPercent);
    if(totalRisk > m_config.maxPortfolioRiskPercent)
    {
        message = StringFormat("Total portfolio risk %.2f%% would exceed maximum %.2f%%",
                               totalRisk, m_config.maxPortfolioRiskPercent);
        PrintFormat("[RISK-EXPOSURE] total_risk=%.2f%% > limit=%.2f%% | entry refused",
                    totalRisk, m_config.maxPortfolioRiskPercent);
        CJsonLogger::LogRiskEvent("RiskGateReject", request.symbol, "TOTAL_RISK_CAP",
            StringFormat("Total risk %.2f%% > limit %.2f%%", totalRisk, m_config.maxPortfolioRiskPercent),
            totalRisk, m_config.maxPortfolioRiskPercent, "");
        return false;
    }

    return true;
}

bool CRiskValidationPipeline::ValidateClusterGovernance(const STradeValidationRequest &request,
                                                        const double tradeRiskPercent,
                                                        string &message)
{
    if(!IsWired())
    {
        message = "Risk validation pipeline is not wired";
        return false;
    }
    SyncConfig();

    if(!m_clusterGovernanceEnabled)
        return true;
    
    string requestClusterCode = CRiskClusterCodec::NormalizeClusterCode(request.clusterCode);
    if(requestClusterCode == "N")
        requestClusterCode = CRiskClusterCodec::NormalizeClusterCode(request.strategyCluster);
    
    if(requestClusterCode == "N")
        return true;
    
    // Cooldown cache: skips the full position scan when this symbol was recently rejected for conflict.
    if(m_clusterMutexEnabled && m_opposingGuard.IsCooldownActive(request.symbol, message))
        return false;
    
    int clusterOpenPositions = 0;
    double clusterOpenRiskPercent = 0.0;
    
    for(int i = 0; i < PositionsTotal(); i++)
    {
        ulong ticket = PositionGetTicket(i);
        if(ticket == 0 || !PositionSelectByTicket(ticket))
            continue;
        if(!IsMagicOwned(PositionGetInteger(POSITION_MAGIC)))
            continue;
        
        string existingSymbol = PositionGetString(POSITION_SYMBOL);
        ENUM_POSITION_TYPE existingType = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
        string existingComment = PositionGetString(POSITION_COMMENT);
        string existingClusterCode = "N";
        CRiskClusterCodec::ParseClusterCodeFromComment(existingComment, existingClusterCode);
        existingClusterCode = CRiskClusterCodec::NormalizeClusterCode(existingClusterCode);
        
        if(existingClusterCode == "N" && existingSymbol == request.symbol)
            existingClusterCode = requestClusterCode;
        
        if(m_clusterMutexEnabled && existingSymbol == request.symbol)
        {
            bool oppositeDirection = ((request.orderType == ORDER_TYPE_BUY && existingType == POSITION_TYPE_SELL) ||
                                      (request.orderType == ORDER_TYPE_SELL && existingType == POSITION_TYPE_BUY));
            if(oppositeDirection &&
               (existingClusterCode == "N" || existingClusterCode != requestClusterCode))
            {
                // Feed the cooldown cache so the next opposing conflict is blocked without a scan.
                            m_opposingGuard.RegisterConflict(request.symbol);
                
                message = StringFormat("Opposing same-symbol cluster conflict (request=%s existing=%s ticket=%I64u)",
                                       requestClusterCode, existingClusterCode, ticket);
                PrintFormat("[RISK-MUTEX-BLOCK] symbol=%s | request_cluster=%s | existing_cluster=%s | request_side=%s | existing_side=%s | ticket=%I64u",
                            request.symbol,
                            requestClusterCode,
                            existingClusterCode,
                            EnumToString(request.orderType),
                            EnumToString(existingType),
                            ticket);
                return false;
            }
        }
        
        if(existingClusterCode == requestClusterCode)
        {
            clusterOpenPositions++;
            clusterOpenRiskPercent += m_host.EstimatePositionRiskPercent(ticket);
        }
    }
    
    int projectedPositions = clusterOpenPositions + 1;
    double projectedRisk = clusterOpenRiskPercent + MathMax(0.0, tradeRiskPercent);
    
    // Per-cluster risk cap first, global default only as the fallback.
    double effectiveClusterRiskCap = m_clusterBudget.GetClusterRiskCap(requestClusterCode,
                                                                       m_maxClusterRiskPercent);
    
    PrintFormat("[RISK-CLUSTER] cluster=%s | open_positions=%d | projected_positions=%d | open_risk=%.2f%% | projected_risk=%.2f%% | caps=%d/%.2f%%",
                requestClusterCode,
                clusterOpenPositions,
                projectedPositions,
                clusterOpenRiskPercent,
                projectedRisk,
                m_maxConcurrentPerCluster,
                effectiveClusterRiskCap);
    
    if(projectedPositions > m_maxConcurrentPerCluster)
    {
        message = StringFormat("Cluster position cap exceeded (%d > %d) for cluster %s",
                               projectedPositions, m_maxConcurrentPerCluster, requestClusterCode);
        return false;
    }
    
    if(projectedRisk > effectiveClusterRiskCap)
    {
        message = StringFormat("Cluster risk cap exceeded (%.2f%% > %.2f%%) for cluster %s",
                               projectedRisk, effectiveClusterRiskCap, requestClusterCode);
        return false;
    }
    
    return true;
}

bool CRiskValidationPipeline::ValidateCorrelationLimits(const STradeValidationRequest &request, string &message, double &correlationRisk)
{
    if(!IsWired())
    {
        message = "Risk validation pipeline is not wired";
        return false;
    }
    SyncConfig();

    return m_tieredCorrelation.ValidateCorrelationLimits(request.symbol, message, correlationRisk,
                                                         m_config.maxPositionsSameBase, m_eaMagicNumber);
}

bool CRiskValidationPipeline::ValidateMarginRequirements(const STradeValidationRequest &request, string &message)
{
    if(!IsWired())
    {
        message = "Risk validation pipeline is not wired";
        return false;
    }
    SyncConfig();

    if(request.symbol == "" || !MathIsValidNumber(request.lotSize) || request.lotSize <= 0.0 ||
       (request.orderType != ORDER_TYPE_BUY && request.orderType != ORDER_TYPE_SELL))
    {
        message = "Invalid market-order margin request";
        return false;
    }

    MqlTick currentTick;
    if(!SymbolInfoTick(request.symbol, currentTick) ||
       !MathIsValidNumber(currentTick.bid) || !MathIsValidNumber(currentTick.ask) ||
       currentTick.bid <= 0.0 || currentTick.ask <= 0.0)
    {
        message = StringFormat("Unable to read valid prices for margin check: %s", request.symbol);
        return false;
    }

    long fillingFlags = 0;
    long executionMode = 0;
    if(!SymbolInfoInteger(request.symbol, SYMBOL_FILLING_MODE, fillingFlags) ||
       !SymbolInfoInteger(request.symbol, SYMBOL_TRADE_EXEMODE, executionMode))
    {
        message = StringFormat("Unable to read broker execution settings for %s", request.symbol);
        return false;
    }

    ENUM_ORDER_TYPE_FILLING fillingMode = ORDER_FILLING_RETURN;
    if((fillingFlags & SYMBOL_FILLING_IOC) != 0)
        fillingMode = ORDER_FILLING_IOC;
    else if((fillingFlags & SYMBOL_FILLING_FOK) != 0)
        fillingMode = ORDER_FILLING_FOK;
    else if(executionMode == SYMBOL_TRADE_EXECUTION_MARKET)
    {
        message = StringFormat("No supported market fill policy for %s", request.symbol);
        return false;
    }

    MqlTradeRequest marginRequest;
    MqlTradeCheckResult marginCheck;
    ZeroMemory(marginRequest);
    ZeroMemory(marginCheck);
    marginRequest.action = TRADE_ACTION_DEAL;
    marginRequest.symbol = request.symbol;
    marginRequest.volume = request.lotSize;
    marginRequest.type = request.orderType;
    marginRequest.price = (request.orderType == ORDER_TYPE_BUY) ? currentTick.ask : currentTick.bid;
    marginRequest.type_filling = fillingMode;
    marginRequest.magic = (ulong)m_eaMagicNumber;

    ResetLastError();
    bool orderCheckPassed = OrderCheck(marginRequest, marginCheck);
    int orderCheckError = GetLastError();
    if(!orderCheckPassed || marginCheck.retcode != 0)
    {
        PrintFormat("[RISK-VALIDATION] Broker margin check failed for %s | retcode=%u | error=%d | %s",
                    request.symbol, marginCheck.retcode, orderCheckError, marginCheck.comment);
        message = StringFormat("Broker margin check failed for %s: %s", request.symbol, marginCheck.comment);
        return false;
    }
    if(!MathIsValidNumber(marginCheck.margin) || marginCheck.margin <= 0.0 ||
       !MathIsValidNumber(marginCheck.margin_free) || marginCheck.margin_free <= 0.0 ||
       !MathIsValidNumber(marginCheck.margin_level) || marginCheck.margin_level <= 0.0)
    {
        message = StringFormat("Broker returned an invalid margin projection for %s", request.symbol);
        return false;
    }

    return m_marginHealth.CheckFreeMarginAndLevel(marginCheck.margin_free, marginCheck.margin_level, message);
}

bool CRiskValidationPipeline::ValidateAccountHealth(const STradeValidationRequest &request, string &message)
{
    if(!IsWired())
    {
        message = "Risk validation pipeline is not wired";
        return false;
    }
    SyncConfig();

    double accountBalanceLocal2 = AccountInfoDouble(ACCOUNT_BALANCE);
    if(accountBalanceLocal2 < m_config.minAccountBalance)  // MIN_ACCOUNT_BALANCE
    {
        message = StringFormat("Account balance too low: %.2f", accountBalanceLocal2);
        return false;
    }
    
    // Drawdown state comes from the host (CUnifiedRiskManager::GetDrawdownState); only isCriticalActive vetoes here.
    SDrawdownState ddState = m_host.GetDrawdownState();
    if(ddState.isCriticalActive)
    {
        message = StringFormat("Drawdown critical: %.2f%% — trading halted by unified risk manager",
                               ddState.currentDrawdownPct);
        return false;
    }
    
    if(m_portfolioRiskManager.IsEmergencyMode())
    {
        message = "Emergency mode active - trading suspended";
        return false;
    }
    
    return true;
}

#endif // CORE_RISK_RISK_VALIDATION_PIPELINE_MQH
