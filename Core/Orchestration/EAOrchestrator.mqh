// EA composition root: owns and wires every trading subsystem (Factory/Builder).
#property strict

// STATUS: ACTIVE — CEAOrchestrator composition root.
// Reachable from: all five EA event handlers via CEAOrchestrator methods.
// See FILE_STATUS.md for full liveness map.

#ifndef CORE_ORCHESTRATION_EA_ORCHESTRATOR_MQH
#define CORE_ORCHESTRATION_EA_ORCHESTRATOR_MQH

#include "../Utils/EAClock.mqh"
#include "OrchestratorFwd.mqh"
#include "SignalGenerator.mqh"
#include "CandidateBuilder.mqh"
#include "TradeExecutor.mqh"
#include "LiveAuthorityResolver.mqh"
#include "../Position/PositionManager.mqh"
#include "../../Core/Registry/MathematicalEngineRegistry.mqh"
#include "../../Core/Registry/NeuralNetRegistry.mqh"
#include "../../Core/Registry/DrawingManagerRegistry.mqh"
#include "../../Core/Registry/ScanSchedulerRegistry.mqh"
#include "../../Core/Management/EnterpriseStrategyManager.mqh"
#include "../../Core/Management/StrategyScoreboard.mqh"
#include "../../Core/Risk/UnifiedRiskManager.mqh"
#include "../../Core/Risk/PositionSizer.mqh"
#include "../../Core/Trading/TradeManager.mqh"
#include "../../Core/Risk/BasketEquityStop.mqh"      // basket-level equity stop (article 23662)
#include "../../Core/Engines/RegimeEngine.mqh"
#include "../../Core/Risk/RiskTierManager.mqh"
#include "../../Core/Risk/SafeModeConfig.mqh"
#include "../../Core/Risk/FullMarginMode.mqh"
#include "../../Core/Processing/SyntheticSpikeMonitor.mqh"
#include "../../Core/Trading/TradeAttributionManager.mqh"
#include "../../Core/Engines/AIEngine.mqh"
#include "../../Core/AI/AIPerformanceFeedback.mqh"
#include "../../Core/AI/ONNXInitManager.mqh"
#include "../../Core/Utils/PythonBridge.mqh"
#include "../../Core/Utils/DiagnosticsLogger.mqh"
#include "../../Core/Cache/ConsensusCache.mqh"
#include "../../AIModules/NextGenStrategyBrain.mqh"
#include "../../AIModules/NeuralNetworkStrategy.mqh"
#include "../../Core/Risk/CompoundingTierManager.mqh"
#include "../../Core/Engines/FamilyStrategyWeightMatrix.mqh"
#include "../../Core/Engines/SessionWeightManager.mqh"
#include "../../Core/Engines/SkewStepAnalyzer.mqh"
#include "../../Core/Risk/UnprotectedPositionTracker.mqh"
#include "../../Core/Utils/ErrorHandling.mqh"
#include "../../Core/Utils/JsonLogger.mqh"
#include "../../Core/Utils/IntentTrace.mqh"
#include "../../Core/Utils/LogMacros.mqh"
#include "../../Core/Utils/Enums.mqh"
#include "../../Core/Utils/Instruments.mqh"
#include "../../Core/Utils/MagicRange.mqh"
#include "../../Core/Engines/MarketAnalysis.mqh"
#include "../../Core/Engines/StructureEngine.mqh"
#include "../../Core/Engines/TrendEngine.mqh"
#include "../../Core/Engines/LiquidityEngine.mqh"
#include "../../Core/Engines/VolatilityEngine.mqh"
#include "../../Core/Strategy/StrategyBase.mqh"
#include "../../Core/Factory/StrategyFactory.mqh"
#include "../../Core/Management/PositionLifecycleManager.mqh"
#include "../../Core/Management/DiagnosticsManager.mqh"
#include "HeartbeatTelemetry.mqh"
#include "../../Core/Signals/SignalDiagnostics.mqh"
#include "../../Core/Utils/DashboardBridge.mqh"
#include "../../Core/Monitoring/PerformanceAnalytics.mqh"
#include "../../Core/Scalp/FastScalpEngine.mqh"
#include "../../Core/Scalp/SpikeHunterEngine.mqh"
#include "../../Core/Scalp/GridRecoveryEngine.mqh"
#include "../../Core/Scalp/ATRScalpingEngine.mqh"
#include "../../Core/Scalp/ScalpSignalCache.mqh"
#include "../../Core/Processing/MultiAssetProfiler.mqh"
#include "../../IndicatorManager.mqh"
#include "../../Core/Registry/RegistryAggregator.mqh"
#include "../../Core/Strategy/StrategyRegistry.mqh"
#include "../../Core/Management/SymbolUniverseBuilder.mqh"
#include "../../Core/Utils/StructuredLogger.mqh"
#include "../../Core/Config/LiveConfigReloader.mqh"
#include "../../Core/Visualization/RiskDashboardPanel.mqh"
#include "../../Core/Monitoring/SymbolHealthMonitor.mqh"
#include "../../crash_recovery_helpers.mqh"
#include <Trade\SymbolInfo.mqh>
#include <Trade\AccountInfo.mqh>
#include <Object.mqh>

// Restored: Round 15 include removals caused compilation errors. These headers provide
// types used transitively across the EA and must remain included until a compile-verified
// per-include removal can be performed.
//
// 1. Core/Utils/Instruments.mqh — IsSyntheticIndexSymbolName used across engine headers
// 2. Core/Engines/MarketAnalysis.mqh — CMarketAnalysis type used by subsystem headers
// 3. Core/Engines/StructureEngine.mqh — CStructureEngine type referenced via registry
// 4. Core/Engines/LiquidityEngine.mqh — CLiquidityEngine type referenced via registry
// 5. Core/Engines/VolatilityEngine.mqh — CVolatilityEngine type referenced via registry
// 6. Core/IndicatorManager.mqh — CIndicatorManager used by drawing/indicator subsystems
// 7. Core/Utils/StructuredLogger.mqh — CStructuredLogger used by logging subsystems
#include "../../Core/Utils/Instruments.mqh"
#include "../../Core/Engines/MarketAnalysis.mqh"
#include "../../Core/Engines/StructureEngine.mqh"
#include "../../Core/Engines/LiquidityEngine.mqh"
#include "../../Core/Engines/VolatilityEngine.mqh"
#include "../../IndicatorManager.mqh"
#include "../../Core/Utils/StructuredLogger.mqh"

// Guarded: CMagicRange (Core/Utils/MagicRange.mqh) is the single owner of this arithmetic.
#ifndef MAGIC_SYMBOL_MULTIPLIER
#define MAGIC_SYMBOL_MULTIPLIER 100
#endif

// Deferred per-symbol init: minimum ms gap between starting the next symbol's engine creation.
// The creation call itself blocks for tens of seconds on CopyClose/iATR, so this gap is a
// lower bound, not the pacing mechanism — one symbol is created per OnTimer tick.
#define DEFERRED_INIT_INTERVAL_MS 100

#define STRATEGY_COUNT 32  // Capacity of the flags array, not a row count: slots 0-31 (SI_MAX = 32), 23 used by the catalog today. Reads are bounds-checked and the builder loops catalog rows, so spare slots stay inert.

#define CRASH_RECOVERY_STATE_FILE "CrashRecoveryState.json"

#include "OrchestratorConfig.mqh"
#include "StrategyConfigBuilder.mqh"

// Included after the engine/profiler/registry headers above because the two stateful
// decomposition hubs are held BY VALUE and need their complete type.
#include "OrchestratorSymbolClassifier.mqh"     // static: symbol / roster classification
#include "OrchestratorStrategyFlagBuilder.mqh"  // static: global + per-symbol strategy flags
#include "OrchestratorModeResolver.mqh"         // static: EA-mode degradation + topology logs
#include "OrchestratorProfitGuard.mqh"          // stateful: daily profit target / trading halt
#include "OrchestratorMathEngineHub.mqh"        // stateful: math engine fleet

class CEAOrchestrator
{
    private:
    CEnhancedErrorHandler       m_errorHandler;
    CUnifiedRiskManager         m_unifiedRiskManager;
    CUnprotectedPositionTracker m_unprotectedTracker;
    CRiskTierManager            m_riskTierManager;
    CCompoundingTierManager     m_compoundingTierManager;
    CFamilyStrategyWeightMatrix m_familyWeightMatrix;
    CSessionWeightManager       m_sessionWeightManager;
    CSkewStepAnalyzer           m_skewStepAnalyzer;
    CPerformanceAnalytics       m_performanceAnalytics;
    CAIPerformanceFeedback      m_aiFeedback;

    CNextGenStrategyBrain       m_aiNextGenBrain;
    CAIEngine*                m_aiEngine;
    CNeuralNetworkStrategy*     m_neuralNetStrategies[];
    string                      m_neuralNetStrategySymbols[];
    bool                        m_aiBrainReady;
    bool                        m_aiEngineReady;
    bool                        m_aiFeedbackReady;
    bool                        m_aiTopologyLogged;
    CTradeAttributionManager    m_attributionManager;
    CPositionSizer              m_positionSizer;
    CSyntheticSpikeMonitor      m_spikeMonitor;
        // ONNX session init retry/backoff state machine (Core/AI/ONNXInitManager.mqh).
        CONNXInitManager            m_onnxInit;
        CPythonBridge*              m_pythonBridge;
    CDashboardBridge*           m_dashboardBridge;

    CTradeManager               m_tradeManager;
    CEnterpriseStrategyManager* m_enterpriseManagers[];
    string                      m_enterpriseManagerSymbols[];
    CConsensusCache             m_consensusCache;
    CFastScalpEngine            m_scalpEngine;
    CSpikeHunterEngine          m_spikeHunter;
    ulong                      m_spikeTickCursors[];
    int                        m_spikeTickCursorCounts[];
    bool                       m_spikeFeedReady;
    int                        m_spikeFeedSymbolCount;
    uint                       m_spikeFeedLastPollMs;
    datetime                   m_spikeBrokerUtcOffsetSec;
    CGridRecoveryEngine         m_gridRecovery;
    CATRScalpingEngine          m_atrScalping;
    CMultiAssetProfiler         m_multiAssetProfiler;
    CScalpSignalCache           m_scalpCache;
    CFullMarginMode             m_fullMarginMode;
    CSafeMode                   m_safeMode;
    CPositionLifecycleManager   m_lifecycleManager;
    CDiagnosticsManager         m_diagnosticsManager;
    CSignalDiagnostics*         m_signalDiagnostics;
    CChartDrawingManager*       m_drawingManagers[];
    string                      m_drawingManagerSymbols[];

    // Bayesian Kelly / equity-curve / ADX / CVaR sizing subsystems
    CEquityCurveManager*        m_equityCurveManager;
    CBayesianKellyModifier*     m_bayesianKellyModifier;
    CEquityCurveLotModifier*    m_equityCurveLotModifier;
    CADXLotModifier*            m_adxModifier;
    datetime                    m_lastCvarLogTime;

    // Per-symbol math engine arrays live in the hub below. Held BY
    // VALUE so construction/teardown order is fixed; the hub OWNS every engine pointer.
    COrchestratorMathEngineHub  m_mathEngineHub;

    CSignalGenerator            m_signalGenerator;
    CCandidateBuilder           m_candidateBuilder;
    CTradeExecutor              m_tradeExecutor;
    CLiveAuthorityResolver      m_liveAuthority;
    CPositionManager            m_positionManager;

    CRegistryAggregator             m_registryAggregator;

    // Live equity/PnL state is owned by CPerformanceAnalytics and CUnifiedRiskManager.

    ENUM_MARKET_REGIME m_currentRegime;
    datetime m_lastTradeTime;
    int    m_totalActivePositions;
    string m_activePairs[];
    bool   m_systemInitialized;
    bool   m_tradingEnabled;
    // Set only after WireAndValidateDependencies() confirms every trading-path manager got
    // all required deps. While false, Initialize() fails and OnInit fails (fail-closed).
    bool   m_dependenciesValid;

    // Heartbeat / rejection funnel counters. Write-only telemetry; no control flow branches on them.
    CHeartbeatTelemetry m_heartbeat;

    ulong    m_scanCycleSequence;
    int      m_cyclesSinceIndicatorSignal;

    // Provenance of AI-contributed executed trades, keyed by open position id and fed into
    // CLiveAuthorityResolver::RecordOutcome on full close so PROVEN_AI promotion accumulates
    // evidence. Parallel arrays because MQL5 forbids dynamic arrays of structs holding arrays.
    ulong    m_execProvPositionIds[];
    int      m_execProvManagerIdx[];
    string   m_execProvContributorCsv[];
    string   m_execProvIndicesCsv[];
    int      m_execProvCount;

    // Off-journal diagnostics logger. Do NOT remove: InitializeEx() writes
    // "MultiStrategyEA_diagnostics.log" and emits [DIAG-LOGGER] journal lines.
    CDiagnosticsLogger m_diagLogger;

    // Daily profit-target / trading-halt state lives in COrchestratorProfitGuard (BY VALUE).
    COrchestratorProfitGuard m_profitGuard;
    CBasketEquityStop      m_basketEquityStop;   // basket-level equity stop
    bool   m_shuttingDown;
    bool   m_bridgesReady;
    datetime m_lastPush;

    // Crash-recovery state: read at the top of Initialize(), applied only AFTER
    // CUnifiedRiskManager::Initialize() (its breaker reset would discard an early restore).
    bool     m_recoveryStateLoaded;
    double   m_savedEquityBaseline;
    double   m_savedPeakEquity;
    int      m_savedDDBreachCount;
    double   m_savedDDMax;
    int      m_savedHaltFlags;      // bit0 = daily-loss halt, bit1 = drawdown halt
    int      m_savedTradingDayKey;  // broker trading day the saved state belongs to
    uint     m_lastStatePersistTime; // GetTickCount() ms, wall clock

    CLiveConfigReloader      m_configReloader;
    // Edge state for the live-config circuit-breaker reset ask: a file left at true must not re-arm trading
    // on an unrelated edit, so the reset fires only on a false->true transition.
    bool                     m_liveCfgBreakerResetSeen;
    CRiskDashboardPanel      m_riskDashboard;
    CSymbolHealthMonitor     m_symbolHealth;
    string                   m_currentCorrId;

    // Dormancy cooldown tracking per symbol
    int    m_dormantConsecutiveCount[];
    datetime m_dormantCooldownUntil[];
    string m_dormantCooldownSymbols[];

    // Scalp blacklist tracking per symbol (time-based cooldown)
    int    m_scalpBlacklistFailCount[];
    bool   m_scalpBlacklisted[];
    datetime m_scalpBlacklistUntil[];
    string m_scalpBlacklistSymbols[];

    int m_managerCount;

    // Deferred per-symbol initialization: math engines + drawing managers are created
    // in OnTimer (one symbol per tick) instead of blocking OnInit. This keeps the EA
    // responsive at startup; engines/drawing are non-critical for the first ticks.
    bool   m_deferredInitEnabled;
    int    m_deferredInitNextSymbol;   // next symbol index to initialize (0..m_managerCount-1)
    uint   m_deferredInitLastTime;     // last deferred init time (GetTickCount64 ms)

    SOrchestratorConfig m_config;

    public:
    CEAOrchestrator() : m_systemInitialized(false), m_tradingEnabled(false),
        m_dependenciesValid(false),
        m_managerCount(0), m_aiEngine(NULL),
        m_pythonBridge(NULL),
        m_lastTradeTime(0), m_scanCycleSequence(0), m_cyclesSinceIndicatorSignal(0),
    m_execProvCount(0),
        m_currentRegime(MARKET_REGIME_UNKNOWN),
        m_totalActivePositions(0),
        m_lastCvarLogTime(0), m_shuttingDown(false), m_bridgesReady(false), m_lastPush(0),
        m_spikeFeedReady(false), m_spikeFeedSymbolCount(0), m_spikeFeedLastPollMs(0),
        m_spikeBrokerUtcOffsetSec(0),
        m_recoveryStateLoaded(false),
        m_savedEquityBaseline(0.0), m_savedPeakEquity(0.0),
        m_savedDDBreachCount(0), m_savedDDMax(0.0),
        m_savedHaltFlags(0), m_savedTradingDayKey(0),
        m_lastStatePersistTime(0),
        m_aiBrainReady(false), m_aiEngineReady(false), m_aiFeedbackReady(false),
        m_aiTopologyLogged(false),
        m_adxModifier(NULL), m_liveCfgBreakerResetSeen(false),
        m_deferredInitEnabled(false), m_deferredInitNextSymbol(0), m_deferredInitLastTime(0)
        // m_onnxInit initialises itself (disabled=false, retryCount=0, lastAttempt=0).
        {
            ArrayResize(m_enterpriseManagers, 0);
        ArrayResize(m_enterpriseManagerSymbols, 0);
        ArrayResize(m_spikeTickCursors, 0);
        ArrayResize(m_spikeTickCursorCounts, 0);
        m_spikeFeedReady = false;
        m_spikeFeedSymbolCount = 0;
        ArrayResize(m_activePairs, 0);
        ArrayResize(m_dormantConsecutiveCount, 0);
        ArrayResize(m_dormantCooldownUntil, 0);
        ArrayResize(m_dormantCooldownSymbols, 0);
        ArrayResize(m_scalpBlacklistFailCount, 0);
        ArrayResize(m_scalpBlacklisted, 0);
        ArrayResize(m_scalpBlacklistUntil, 0);
        ArrayResize(m_scalpBlacklistSymbols, 0);
    }

    ~CEAOrchestrator() {}

    void Shutdown()
    {
        // Set the shutdown flag FIRST: OnTimer must not touch resources being released.
        m_shuttingDown = true;

        // State that must survive goes to disk FIRST. The terminal kills an OnDeinit that runs past
        // about 2.5 s, and this one does: the 2026-11-13 demo journal ends
        // "[DASHBOARD-BRIDGE] ... shutting down" at 14:38:01.532 and "Abnormal termination" at
        // 14:38:06.010 with neither the scoreboard line nor "[EAOrchestrator] Shutdown complete"
        // between them. Both writes used to sit at the bottom of this method, behind the teardown
        // that gets killed, so a removed EA lost its strategy scoreboard and its circuit-breaker
        // state every time. Every object they read is still alive at this point.
        if(m_systemInitialized)
        {
            PersistStrategyScoreboard();
            PersistRiskRuntimeState(true);
        }

        // Math engine Deinit()/delete ordering owned by ReleaseAll().
        m_mathEngineHub.ReleaseAll();

        // EA owns the modifiers; PositionSizer holds only non-owning refs
        if(m_positionSizer.IsInitialized())
        {
            m_positionSizer.ClearModifiers();
        }

        if(m_bayesianKellyModifier != NULL) { delete m_bayesianKellyModifier; m_bayesianKellyModifier = NULL; }
        if(m_equityCurveLotModifier != NULL) { delete m_equityCurveLotModifier; m_equityCurveLotModifier = NULL; }
        if(m_adxModifier != NULL) { delete m_adxModifier; m_adxModifier = NULL; }
        if(m_equityCurveManager != NULL) { delete m_equityCurveManager; m_equityCurveManager = NULL; }

        if(m_dashboardBridge != NULL) { m_dashboardBridge.Shutdown(); delete m_dashboardBridge; m_dashboardBridge = NULL; }

        for(int i = 0; i < ArraySize(m_drawingManagers); i++)
        {
            if(m_drawingManagers[i] != NULL) { delete m_drawingManagers[i]; m_drawingManagers[i] = NULL; }
        }
        ArrayResize(m_drawingManagers, 0);
        ArrayResize(m_drawingManagerSymbols, 0);

        CleanupAISubsystems();

        CJsonLogger::Shutdown();
        
        m_riskDashboard.Destroy();
        m_symbolHealth.SetEnabled(false);

        if(m_signalDiagnostics != NULL)
        {
            m_signalDiagnostics.Shutdown();
            delete m_signalDiagnostics;
            m_signalDiagnostics = NULL;
        }

        m_diagLogger.Deinit();

        // Attribution diag print BEFORE releasing enterprise managers (which clears the data)
        m_attributionManager.NNDiagPrintSummary("deinit");

        // (The scoreboard was written at the top of this method, before any teardown.)

        ReleaseEnterpriseManagers();
        ReleaseNeuralNetStrategies();

        if(m_pythonBridge != NULL)
        {
            m_pythonBridge.Shutdown();
            delete m_pythonBridge;
            m_pythonBridge = NULL;
        }
        g_pythonBridge = NULL;

        CStrategyRegistry* strategyRegistry = m_registryAggregator.GetStrategyRegistry();
        if(strategyRegistry != NULL)
        strategyRegistry.Reset();

        // Destroy error handler singleton (must be before IndicatorManager destruction)
        CEnhancedErrorHandler::DestroyInstance();

        m_spikeHunter.Deinit();
        m_gridRecovery.Deinit();
        m_atrScalping.Deinit();

        // Explicit Deinit flushes async trade persistence
        m_tradeManager.Deinit();

        m_scalpCache.Cleanup();


        // (Risk runtime state was written at the top of this method, before any teardown.)

    m_systemInitialized = false;
    m_tradingEnabled = false;
    m_dependenciesValid = false;

    Print("[EAOrchestrator] Shutdown complete");
}

// Apply crash-recovery state; call only after CUnifiedRiskManager::Initialize().
void RestoreRiskRuntimeState()
{
    if(!m_recoveryStateLoaded)
        return;

    // Day-scoped fields (daily-start baseline, daily-loss halt) must not cross broker days.
    // version:1 files carry no day key, so they restore only the non-day-scoped fields.
    int currentDayKey = m_unifiedRiskManager.GetCurrentTradingDayKey();
    bool dayMatches = (m_savedTradingDayKey != 0 && m_savedTradingDayKey == currentDayKey);

    bool restoreDailyLossHalt = dayMatches && (m_savedHaltFlags & 1) != 0;
    bool restoreTradingHalt   = (m_savedHaltFlags & 2) != 0;

    m_unifiedRiskManager.RestoreCircuitBreakerState(
        m_savedPeakEquity,
        dayMatches ? m_savedEquityBaseline : 0.0,
        m_savedDDBreachCount,
        m_savedDDMax,
        restoreDailyLossHalt,
        restoreTradingHalt);

    // Otherwise the first CheckAndResetDailyLimits() would re-anchor the restored baseline.
    if(dayMatches)
        m_unifiedRiskManager.SeedTradingDayKey(m_savedTradingDayKey);

    PrintFormat("[RECOVERY] Applied after risk manager init | dayKey saved=%d current=%d (%s) | dailyHalt=%s | drawdownHalt=%s",
                m_savedTradingDayKey, currentDayKey,
                dayMatches ? "same broker day" : "stale - daily budget re-anchored",
                restoreDailyLossHalt ? "RESUMED" : "clear",
                restoreTradingHalt ? "RESUMED" : "clear");

    m_recoveryStateLoaded = false;
}

// Persist circuit-breaker state. Throttled unless forced.
void PersistRiskRuntimeState(const bool force)
{
    // Wall-clock throttle: TimeCurrent() only advances with ticks, so gating on it would stall
    // persistence on a quiet symbol or over a weekend. The day key stays on TimeCurrent().
    uint nowMs = GetTickCount();
    if(!force && m_lastStatePersistTime != 0 && (nowMs - m_lastStatePersistTime) < 30000)
        return;
    m_lastStatePersistTime = nowMs;

    int haltFlags = 0;
    if(m_unifiedRiskManager.IsDailyLossHaltActive())
        haltFlags |= 1;
    if(!m_unifiedRiskManager.IsTradingEnabled())
        haltFlags |= 2;

    if(WriteCrashRecoveryState(CRASH_RECOVERY_STATE_FILE,
    m_unifiedRiskManager.GetDailyStartEquity(),
    m_unifiedRiskManager.GetPeakEquity(),
    m_unifiedRiskManager.GetDrawdownBreachCount(),
    m_unifiedRiskManager.GetMaxDrawdownFromPeak(),
    haltFlags,
    m_unifiedRiskManager.GetCurrentTradingDayKey()))
    {
        // Log only when a halt is being recorded, so the 30s cadence stays quiet.
        if(haltFlags != 0)
            PrintFormat("[RECOVERY] State written | haltFlags=%d (bit0 daily-loss, bit1 drawdown) | peakEquity=%.2f",
                        haltFlags, m_unifiedRiskManager.GetPeakEquity());
    }
    else
    {
        PrintFormat("[RECOVERY] WARNING: Failed to write crash recovery state to %s", CRASH_RECOVERY_STATE_FILE);
    }
}

void CleanupOnInitFailure()
{
    m_shuttingDown = true;
    m_systemInitialized = false;
    m_tradingEnabled = false;
    m_dependenciesValid = false;

    CleanupAISubsystems();
    ReleaseEnterpriseManagers();
    ReleaseNeuralNetStrategies();

    for(int i = 0; i < ArraySize(m_drawingManagers); i++)
    {
        if(m_drawingManagers[i] != NULL) { delete m_drawingManagers[i]; m_drawingManagers[i] = NULL; }
    }
    ArrayResize(m_drawingManagers, 0);
    ArrayResize(m_drawingManagerSymbols, 0);

    m_mathEngineHub.ReleaseAll();

    if(m_positionSizer.IsInitialized())
        m_positionSizer.ClearModifiers();
    if(m_bayesianKellyModifier != NULL) { delete m_bayesianKellyModifier; m_bayesianKellyModifier = NULL; }
    if(m_equityCurveLotModifier != NULL) { delete m_equityCurveLotModifier; m_equityCurveLotModifier = NULL; }
    if(m_adxModifier != NULL) { delete m_adxModifier; m_adxModifier = NULL; }
    if(m_equityCurveManager != NULL) { delete m_equityCurveManager; m_equityCurveManager = NULL; }

    m_spikeHunter.Deinit();
    m_gridRecovery.Deinit();
    m_atrScalping.Deinit();
    m_tradeManager.Deinit();
    m_scalpCache.Cleanup();

    m_registryAggregator.Deinitialize();
    CEnhancedErrorHandler::DestroyInstance();

    if(m_pythonBridge != NULL)
    {
        m_pythonBridge.Shutdown();
        delete m_pythonBridge;
        m_pythonBridge = NULL;
    }
    g_pythonBridge = NULL;

    if(m_dashboardBridge != NULL)
    {
        m_dashboardBridge.Shutdown();
        delete m_dashboardBridge;
        m_dashboardBridge = NULL;
    }

    if(m_signalDiagnostics != NULL)
    {
        m_signalDiagnostics.Shutdown();
        delete m_signalDiagnostics;
        m_signalDiagnostics = NULL;
    }
}


bool InitializePythonBridge()
{
    m_pythonBridge = NULL;
    g_pythonBridge = NULL;
    if(m_config.pythonBridgeMode == PYTHON_BRIDGE_OFF)
        return true;

    m_pythonBridge = new CPythonBridge();
    if(m_pythonBridge == NULL)
    {
        Print("[PYTHON-BRIDGE] WARNING: Allocation failed; bridge-dependent strategies remain unavailable");
        return false;
    }
    g_pythonBridge = m_pythonBridge;

    if(!m_pythonBridge.Initialize(
        m_config.pythonBridgeEndpoint,
        m_config.pythonBridgeMode,
        m_config.pythonBridgeRequestTimeoutMs,
        m_config.pythonBridgeHeartbeatTimeoutSec,
        m_config.pythonBridgeMaxReconnectAttempts,
        m_config.pythonBridgeReconnectBackoffMs,
        m_config.pythonBridgeAuthToken))
    {
        Print("[PYTHON-BRIDGE] WARNING: Initialization failed; traditional strategies remain available");
        return false;
    }
    if(!m_pythonBridge.SendHeartbeat())
        Print("[PYTHON-BRIDGE] WARNING: Initial health check failed; bridge-dependent strategies remain unavailable");
    return true;
}

// Initialize from config only: the orchestrator creates and owns every manager.
bool Initialize(const SOrchestratorConfig& config)
{
    // Read now, before anything can fail; apply after CUnifiedRiskManager::Initialize, which
    // resets peak equity, breach count and both halts. The crash file is a record: never delete it.
    m_recoveryStateLoaded = false;
    m_savedEquityBaseline = 0.0;
    m_savedPeakEquity     = 0.0;
    m_savedDDBreachCount  = 0;
    m_savedDDMax          = 0.0;
    m_savedHaltFlags      = 0;
    m_savedTradingDayKey  = 0;

    string savedTimestamp = "";
    if(ReadCrashRecoveryState(CRASH_RECOVERY_STATE_FILE,
    m_savedEquityBaseline, m_savedPeakEquity,
    m_savedDDBreachCount, m_savedDDMax, savedTimestamp,
    m_savedHaltFlags, m_savedTradingDayKey))
    {
        m_recoveryStateLoaded = true;
        PrintFormat("[RECOVERY] Crash recovery state loaded from %s | equityBaseline=%.2f | peakEquity=%.2f | ddBreachCount=%d | ddMax=%.2f%% | haltFlags=%d | dayKey=%d | timestamp=%s | applying after risk manager init",
        CRASH_RECOVERY_STATE_FILE, m_savedEquityBaseline, m_savedPeakEquity, m_savedDDBreachCount,
        m_savedDDMax, m_savedHaltFlags, m_savedTradingDayKey, savedTimestamp);
    }
    else
    {
        PrintFormat("[RECOVERY] No valid crash recovery state found at %s (first run or file corrupted)", CRASH_RECOVERY_STATE_FILE);
    }

m_config = config;

// Structured JSON logger: its own verbosity gate controls what gets written
string jsonLogFile = "EA_" + _Symbol + "_json.log";
ENUM_LOG_VERBOSITY jsonVerbosity = (ENUM_LOG_VERBOSITY)m_config.logVerbosity;
if(!CJsonLogger::Initialize(jsonLogFile, jsonVerbosity))
{
    Print("[JSON-LOGGER] WARNING: Failed to initialize JSON logger");
}
else
{
    PrintFormat("[JSON-LOGGER] Initialized: %s (verbosity=%s)", jsonLogFile, EnumToString(jsonVerbosity));
}

CStrategyConfigBuilder::Initialize(m_config);

// The universe filter uses symbolMaxSpreadPoints, the config knob for this. The 15000-point
// maxEntrySpreadPoints stays where it belongs - a catastrophic-quote backstop at send time.
SSymbolValidationConfig symConfig;
symConfig.maxSpreadPoints = m_config.symbolMaxSpreadPoints;
symConfig.minDailyVolumeLots = m_config.symbolMinDailyVolumeLots;
symConfig.enableVolumeCheck = m_config.symbolEnableVolumeCheck;

string validatedSymbols[];
if(!CSymbolUniverseBuilder::Build(m_config.symbolsToTrade, validatedSymbols, symConfig))
{
    Print("[CRITICAL] Symbol universe validation failed - no valid symbols accepted");
    CleanupOnInitFailure();
    return false;
}

int symbolCount = ArraySize(validatedSymbols);
if(symbolCount <= 0)
{
    Print("[CRITICAL] No valid symbols after validation");
    CleanupOnInitFailure();
    return false;
}

string resolvedUniverse = "";
for(int i = 0; i < symbolCount; i++)
{
    if(i > 0)
        resolvedUniverse += ",";
    resolvedUniverse += validatedSymbols[i];
}
PrintFormat("[SYMBOL-UNIVERSE] chart=%s | configured_list_authoritative=true | resolved=%s",
            _Symbol, resolvedUniverse);

m_managerCount = symbolCount;
ArrayResize(m_enterpriseManagers, symbolCount);
ArrayResize(m_enterpriseManagerSymbols, symbolCount);

for(int i = 0; i < symbolCount; i++)
{
    m_enterpriseManagerSymbols[i] = validatedSymbols[i];
}

// m_activePairs mirrors the validated universe for legacy consumers
ArrayResize(m_activePairs, symbolCount);
ArrayCopy(m_activePairs, validatedSymbols);

if(!InitializeSubsystems())
{
    CleanupOnInitFailure();
    return false;
}

// The registry aggregator must exist BEFORE BuildStrategyRegistry(): its
// GetStrategyRegistry() would return NULL and OnInit would fail silently.
if(!m_registryAggregator.Initialize())
{
    Print("[CRITICAL] RegistryAggregator initialization FAILED");
    return false;
}

ApplyCatalogWeightOverrides();

bool strategyFlags[];
BuildStrategyFlags(strategyFlags);
CStrategyRegistry* strategyRegistry = m_registryAggregator.GetStrategyRegistry();
if(!BuildStrategyRegistry(strategyFlags))
{
    CleanupOnInitFailure();
    return false;
}

InitializePythonBridge();

if(!InitializeEnterpriseManagers())
{
    CleanupOnInitFailure();
    return false;
}

if(!InitializeAISubsystems())
    Print("[AI] WARNING: Optional AI initialization incomplete; continuing with every healthy voter");

ReconcileStrategyRegistry();
ENUM_EA_MODE effectiveMode = ResolveEffectiveEAMode();
strategyRegistry = m_registryAggregator.GetStrategyRegistry();
if(strategyRegistry != NULL && effectiveMode != strategyRegistry.GetMode())
{
    PrintFormat("[STRATEGY-REGISTRY] Requested mode=%s degraded to %s based on active strategy availability",
                EAModeToString(m_config.eaMode), EAModeToString(effectiveMode));
    strategyRegistry.SetMode(effectiveMode);
}

if(m_config.strictEAMode && effectiveMode != m_config.eaMode)
{
    PrintFormat("[CRITICAL] Strict EA Mode enabled but mode degraded from %s to %s",
                EAModeToString(m_config.eaMode), EAModeToString(effectiveMode));
    CleanupOnInitFailure();
    return false;
}

m_liveAuthority.Configure(effectiveMode,
                          m_config.aiStandaloneMinConfidence,
                          m_config.aiBootstrapRiskMultiplier,
                          2,
                          m_config.authorityMinExpectancyR,
                          m_config.authorityMinProfitFactor,
                          m_config.authorityMinSamples,
                          m_config.authorityMinCostScore,
                          m_config.authorityMinReadinessScore,
                          m_config.authorityMinContextScore,
                          m_config.aiPromotedRiskMultiplier);

for(int mi = 0; mi < ArraySize(m_enterpriseManagers); mi++)
{
    if(m_enterpriseManagers[mi] != NULL)
        m_enterpriseManagers[mi].SyncEnabledWithRegistry();
}
ReconcileStrategyRegistry();

if(m_config.eaMode == EA_MODE_AI_ONLY && !HasHealthyAILiveVoter())
{
    Print("[CRITICAL] AI_ONLY requested but no healthy, enabled, live-voting AI strategy is available");
    CleanupOnInitFailure();
    return false;
}

if(strategyRegistry != NULL)
    PrintFormat("[STRATEGY-REGISTRY] %s", strategyRegistry.BuildStatusReport());
LogAIRuntimeTopology();
LogPositionLifecycleConfig();

m_dashboardBridge = new CDashboardBridge();
if(m_dashboardBridge == NULL)
{
    Print("[CRITICAL] Dashboard Bridge allocation FAILED");
    CleanupOnInitFailure();
    return false;
}
m_dashboardBridge.Initialize(
m_config.dashboardEndpoint,
m_config.dashboardEnabled,
m_config.dashboardPushIntervalSec,
1000, 5000,
m_config.dashboardApiKey
);
// No SetEnabled here: a second writer re-enabled the bridge after Initialize had already decided
// from the same input, so a "disabled by configuration" line was followed by 1208 failed pushes in
// one session. One input, one decision.

Print("[HEALTH-CHECK] Performing startup validation...");
bool healthCheckPassed = true;
if(m_config.enableAIMode) {
    int aiFailures = 0;
    if(!m_aiBrainReady) aiFailures++;
    if(!m_aiEngineReady && m_config.enableNeuralNetwork) aiFailures++;
    if(aiFailures > 0) {
        PrintFormat("[HEALTH-CHECK] WARNING: %d AI component(s) failed to initialize", aiFailures);
    }
    else {
        Print("[HEALTH-CHECK] AI subsystem: OK");
    }
}
if(m_config.pythonBridgeMode != PYTHON_BRIDGE_OFF && m_pythonBridge != NULL) {
    if(!m_pythonBridge.IsConnected()) {
        Print("[HEALTH-CHECK] WARNING: Python bridge not connected - using local AI fallback");
    }
    else {
        Print("[HEALTH-CHECK] Python bridge: OK");
    }
}
if(!m_unifiedRiskManager.IsInitialized()) {
    Print("[HEALTH-CHECK] CRITICAL: Risk manager not initialized!");
    healthCheckPassed = false;
}
else {
    Print("[HEALTH-CHECK] Risk manager: OK");
}

if(!InitializeComponents())
{
    CleanupOnInitFailure();
    return false;
}

    m_systemInitialized = true;
    m_tradingEnabled = true;

    // Restore per-row performance history after the roster is populated and reconciled, so the
    // bounded singleton health scores do not reset to their 0.55 prior on every restart.
    RestoreStrategyScoreboard();

    // All cross-manager SetDependencies/SetManagers calls plus their validation live here;
    // a forgotten wiring fails init loudly instead of dereferencing NULL mid-trade.
    WireAndValidateDependencies();
    if(!m_dependenciesValid)
    {
        Print("[CRITICAL] EAOrchestrator: dependency wiring validation FAILED - aborting initialization");
        m_systemInitialized = false;
        m_tradingEnabled = false;
        CleanupOnInitFailure();
        return false;
    }

    m_configReloader.Init("Config/live_overrides.json", 30);
    
    // The four IConfigCallback stubs that lived here printed "[LIVE-CONFIG] <section> section reloaded" and
    // discarded the JSON they were handed; a class declared inside a method cannot reach this owner, so no
    // callback at that seam could have applied a value. The owner consumes the reload from OnTimer now.
    Print("[LIVE-CONFIG] live overrides armed | applied=risk.* only | ignored=weights,thresholds,symbols,ai,engines (unsupported; no strategy behavior changes)");
    
    m_riskDashboard.Init(ChartID(), CORNER_RIGHT_UPPER, 10, 10);
    
    m_symbolHealth.Init(30, 120, 3.0, 300, true);
    
    Print("[EAOrchestrator] Initialized with ", symbolCount, " symbol managers");
    return true;
}

bool InitializeSubsystems()
{
    m_tradeManager.SetOrderFillMode(m_config.orderFillingMode);
    m_tradeManager.SetSlippage((uint)MathMax(1, m_config.tradeSlippagePoints));
    m_tradeManager.SetExecutionCostLimits(m_config.maxEntrySpreadPoints, m_config.maxEntryDriftPoints);
    m_tradeManager.SetSymbolSpreadOverrides(m_config.symbolHardSpreadOverridesCsv);
    m_tradeManager.SetProtectiveModifyCooldownSeconds(m_config.protectiveModifyCooldownSec);
    m_tradeManager.SetDynamicSlippageConfig(m_config.enableDynamicSlippage, m_config.dynamicSlippageAtrPercent,
    (uint)m_config.dynamicSlippageMinPoints, (uint)m_config.dynamicSlippageMaxMultiplier,
    m_config.dynamicSlippageAtrPeriod);
    if(!m_tradeManager.Initialize(m_config.magicNumber))
    {
        Print("[CRITICAL] Failed to initialize TradeManager");
        return false;
    }
    // Configure the magic ownership window as early as possible so no consumer evaluates
    // magic numbers against an unset range; re-run below with the real symbol count.
    ConfigureMagicOwnership(m_config.magicNumber, 0);
    m_tradeManager.SetMagicRangeMax(g_magicMax);
    m_tradeManager.SetLogLevel(m_config.logLevel);

    SUnifiedRiskConfig unifiedRiskConfig;
    unifiedRiskConfig.baseRiskPerTradePercent = m_config.maxRiskPerTrade;
    unifiedRiskConfig.minRiskPerTradePercent  = MathMin(0.1, m_config.maxRiskPerTrade);
    unifiedRiskConfig.maxRiskPerTradePercent  = m_config.maxRiskPerTrade;
    unifiedRiskConfig.maxDailyRiskPercent     = m_config.maxDailyRisk;
    unifiedRiskConfig.maxPortfolioRiskPercent = m_config.maxPortfolioRisk;
    unifiedRiskConfig.correlationThreshold    = 0.7;
    unifiedRiskConfig.correlationReduceThreshold = 0.4;
    unifiedRiskConfig.correlationBlockThreshold  = 0.7;
    unifiedRiskConfig.maxPositionsSameBase    = m_config.maxPositionsSameBase;
    unifiedRiskConfig.maxPositionsTotal       = m_config.maxPositionsTotal;
    unifiedRiskConfig.maxPositionsPerSymbol   = m_config.maxPositionsPerSymbol;
    unifiedRiskConfig.maxFamilyPositions      = m_config.maxFamilyPositions;
    unifiedRiskConfig.drawdownWarningPercent  = m_config.maxDrawdown * 0.7;
    unifiedRiskConfig.drawdownCriticalPercent = m_config.maxDrawdown;
    unifiedRiskConfig.adaptationMinTrades     = 10;
    unifiedRiskConfig.enableAdaptiveSizing    = m_config.useEnhancedRisk;
    unifiedRiskConfig.enableAuditLogging      = true;
    unifiedRiskConfig.auditLogFile            = "risk_audit_" + _Symbol + ".log";
    unifiedRiskConfig.minLotRiskMultiplier    = m_config.EffectiveMinLotRiskMultiplier();
    unifiedRiskConfig.allowMinLotRoundUp      = m_config.allowMinLotRoundUp;
    unifiedRiskConfig.scaleLotToSymbolBudget  = m_config.scaleLotToSymbolBudget;
    unifiedRiskConfig.dailyLossLimitPercent   = m_config.dailyLossLimitPercent;
    unifiedRiskConfig.minAccountBalance       = m_config.riskValidationMinAccountBalance;

    if(!m_unifiedRiskManager.Initialize(unifiedRiskConfig, &m_performanceAnalytics))
    {
        Print("[CRITICAL] UnifiedRiskManager failed to initialize!");
        return false;
    }
    m_tradeManager.SetExecutionRiskManager(&m_unifiedRiskManager);

    // Applied only after the risk manager reset breakers/halts; restoring earlier gets overwritten.
    RestoreRiskRuntimeState();
    m_unifiedRiskManager.SetEAMagicNumber(m_config.magicNumber);
    Print("[INIT] UnifiedRiskManager initialized as single risk authority");

    // Crisis limits and hardcoded thresholds (Item 19): bind operator inputs to class members.
    m_unifiedRiskManager.GetPortfolioRiskManager().SetCVaRConfidence(m_config.portfolioRiskCvarConfidence);
    m_unifiedRiskManager.GetPortfolioRiskManager().SetCVaRMaxRisk(m_config.portfolioRiskCvarMaxRisk);
    m_unifiedRiskManager.GetPortfolioRiskManager().SetMaxEquityCurveHistory(m_config.portfolioRiskMaxEquityCurveHistory);
    m_unifiedRiskManager.GetPortfolioRiskManager().SetStopFallbackPoints(m_config.portfolioRiskStopFallbackPoints);
    m_unifiedRiskManager.ConfigureMarginHealth(m_config.riskMarginHealthMaxFreeMarginUsage,
                                               m_config.riskMarginHealthMinMarginLevel);

    SPositionSizingParams sizingParams;
    sizingParams.sizingMode       = POSITION_SIZING_FIXED_RISK;
    sizingParams.fixedLotSize     = m_config.lotSize;
    sizingParams.riskPercent      = m_config.maxRiskPerTrade;
    sizingParams.atrPeriod        = 14;
    sizingParams.atrMultiplier    = 1.5;
    sizingParams.maxLotSize       = m_config.positionSizerMaxLotSize;
    sizingParams.minLotSize       = MIN_LOT_SIZE;
    sizingParams.volatilityLookback = m_config.positionSizerVolatilityLookback;
    sizingParams.equityCurveLookback = m_config.positionSizerEquityCurveLookback;

    if(!m_positionSizer.Initialize(sizingParams))
    {
        Print("[CRITICAL] PositionSizer initialization FAILED");
        return false;
    }
else
{
    Print("[INIT] PositionSizer initialized �?Mode: RISK_PERCENT, Risk: ", DoubleToString(sizingParams.riskPercent, 2), "%");
}

m_riskTierManager.SetTier(m_config.riskTier);
m_riskTierManager.ApplyToRiskManager(m_unifiedRiskManager, &m_performanceAnalytics,
m_config.maxDailyRisk, m_config.maxPortfolioRisk,
m_config.maxDrawdown * 0.7, m_config.maxDrawdown,
m_config.dailyLossLimitPercent);

// Correlation sizing lives in the risk pipeline's REDUCE tier only: the sizer's own correlation
// shrink was gated by useCorrelationAdjustment, which nothing ever set true.
m_positionSizer.SetLogLevel(m_config.logLevel);
m_positionSizer.SetAllowMinLotRoundUp(m_config.allowMinLotRoundUp);
m_positionSizer.SetMinLotRiskMultiplier(m_config.EffectiveMinLotRiskMultiplier());

SPositionSizingParams tierBoundSizingParams = m_positionSizer.GetParameters();
tierBoundSizingParams.riskPercent = MathMin(m_config.maxRiskPerTrade,
                                            m_unifiedRiskManager.GetActiveRiskPerTradePercent());
if(!m_positionSizer.SetParameters(tierBoundSizingParams))
    Print("[RISK-ENVELOPE] WARNING: failed to apply the operator-capped risk to PositionSizer");
m_riskTierManager.ApplyToTradeManager(m_tradeManager);

m_equityCurveManager = new CEquityCurveManager(m_config.equityCurveEmaPeriod, m_config.equityCurveReductionFactor, 1.0);
if(m_equityCurveManager != NULL)
PrintFormat("[RISK] EquityCurveManager initialized with emaPeriod=%d", m_config.equityCurveEmaPeriod);
else
Print("[RISK] WARNING: Failed to create EquityCurveManager �?equity curve sizing disabled");

// Basket equity stop: configure before the trading loop
m_basketEquityStop.Configure(m_config.basketEquityStopEnabled,
                             m_config.basketEquityStopDrawdownPct,
                             m_config.basketEquityStopCloseOnBreach,
                             GetPointer(m_tradeManager), (int)m_config.magicNumber);

m_bayesianKellyModifier = new CBayesianKellyModifier(m_config.kellyFraction);
if(m_bayesianKellyModifier != NULL)
{
    m_positionSizer.AddModifier(m_bayesianKellyModifier);
    PrintFormat("[RISK] BayesianKelly modifier initialized with kellyFraction=%.2f", m_config.kellyFraction);
}
else
{
    Print("[RISK] WARNING: Failed to create BayesianKelly modifier");
}

m_equityCurveLotModifier = new CEquityCurveLotModifier(m_equityCurveManager);
if(m_equityCurveLotModifier != NULL)
{
    m_positionSizer.AddModifier(m_equityCurveLotModifier);
    Print("[RISK] EquityCurveLotModifier added to position sizer modifier chain");
}
else
{
    Print("[RISK] WARNING: Failed to create EquityCurveLotModifier");
}

m_adxModifier = new CADXLotModifier();
if(m_adxModifier != NULL)
{
    if(m_adxModifier.Initialize(_Symbol, PERIOD_CURRENT, 14))
    {
        m_adxModifier.SetMinMultiplier(m_config.adxMinLotMultiplier);
        m_adxModifier.SetAllowNoTrendTrading(m_config.adxAllowNoTrendTrading);
        m_positionSizer.AddModifier(m_adxModifier);
        PrintFormat("[ADX-TIERING] floor=%.2f | noTrend=%s | tiers=weak0.50/normal1.00/strong1.30/veryStrong1.50(constants, no input) | weakTierShrinks=%s",
                    m_config.adxMinLotMultiplier,
                    m_config.adxAllowNoTrendTrading ? "no_adjustment" : "block_0x",
                    m_config.adxMinLotMultiplier > 0.50 ? "no" : "yes");
        Print("[ADX-MODIFIER] Initialized and added to position sizer modifier chain");
    }
else
{
    Print("[ADX-MODIFIER] WARNING: Failed to initialize �?ADX sizing disabled");
    delete m_adxModifier;
    m_adxModifier = NULL;
}
}

m_unifiedRiskManager.ConfigureClusterGovernance(m_config.enableClusterRiskGovernance,
MathMax(1, m_config.riskMaxConcurrentPerCluster),
MathMax(0.1, m_config.riskMaxClusterExposurePct),
m_config.enableClusterMutex);
m_unifiedRiskManager.SyncClusterPositionCounts();

if(m_config.enableCompoundingTiers)
{
    if(m_compoundingTierManager.Initialize(true))
    {
        m_compoundingTierManager.ApplyTierToRiskManager(m_unifiedRiskManager);
        m_compoundingTierManager.ApplyTierToPositionSizer(m_positionSizer, m_unifiedRiskManager);
        Print("[INIT] CompoundingTierManager initialized �?auto-switch ENABLED");
    }
else
{
    Print("[INIT] WARNING: CompoundingTierManager initialization failed �?using static tier");
}
}
else
{
    Print("[INIT] CompoundingTierManager disabled �?using static tier");
}

if(m_config.enableSessionWeights)
{
    m_sessionWeightManager.Initialize(true, m_config.sessionDSTOffsetHours);
    PrintFormat("[INIT] SessionWeightManager initialized �?session-aware adjustments ENABLED (DST offset=%d hours)", m_config.sessionDSTOffsetHours);
}
else
{
    Print("[INIT] SessionWeightManager disabled");
}

if(m_config.enableSkewStepAnalyzer)
{
    m_skewStepAnalyzer.Initialize(m_config.skewStepBufferSize, m_config.skewStepCalmThreshold, m_config.skewStepSmallThreshold, m_config.skewStepLargeThreshold);
    PrintFormat("[INIT] SkewStepAnalyzer initialized �?bufferSize=%d, calmThreshold=%.2f, smallThreshold=%.2f, largeThreshold=%.2f",
    m_config.skewStepBufferSize, m_config.skewStepCalmThreshold, m_config.skewStepSmallThreshold, m_config.skewStepLargeThreshold);
}
else
{
    Print("[INIT] SkewStepAnalyzer disabled");
}

if(m_config.enableFamilyWeightMatrix)
{
    m_familyWeightMatrix.Initialize();
    Print("[INIT] FamilyStrategyWeightMatrix initialized �?per-family cluster weighting ENABLED");
}
else
{
    Print("[INIT] FamilyStrategyWeightMatrix disabled");
}

// No magic-range arguments here: with an empty universe they yielded [base, 13], so every
// no-SL position looked external. Ownership resolves through CMagicRange, set below.
m_unprotectedTracker.Initialize(&m_tradeManager, &m_unifiedRiskManager,
m_config.unprotectedRemediationIntervalSec, m_config.unprotectedMaxRestoreAttempts);

if(m_config.riskTier == RISK_TIER_FULL_MARGIN)
{
    SFullMarginConfig fmConfig = m_riskTierManager.GetFullMarginConfig();
    if(!m_fullMarginMode.Initialize(fmConfig))
    Print("[INIT] WARNING: Full-margin mode initialization failed");
else
Print("[INIT] Full-margin aggressive mode ENABLED");
}
else if(m_config.riskTier == RISK_TIER_CONSERVATIVE)
{
    SSafeModeConfig smConfig = m_riskTierManager.GetSafeModeConfig();
    if(!m_safeMode.Initialize(smConfig))
    Print("[INIT] WARNING: Safe mode initialization failed");
else
{
    SSafeModeConfig announced = m_safeMode.GetConfig();
    PrintFormat("[INIT] Conservative safe mode ENABLED | enforced: minConfidence>=%.2f, minVoters>=%d, quorum>=%.2f, spread<=%.2f*ATR, noStacking(per-symbol cap -> %d) | unavailable: FX kill-zone schedule (24/7 synthetic roster) and news avoidance (no calendar feed)",
                announced.minConfidence, announced.minVoters, announced.minQuorumThreshold,
                announced.maxSpreadATRRatio, 1);
}
}

if(m_lifecycleManager.Initialize(&m_tradeManager, &m_consensusCache, &m_riskTierManager, &m_safeMode, (int)m_config.magicNumber))
{
    m_lifecycleManager.ConfigureSRE(m_config.enableSignalReversalExit, m_config.signalReversalMinConfidence,
    m_config.signalReversalProfitGuard, m_config.signalReversalMinLossR,
    m_config.signalReversalMaxLossR, m_config.signalReversalMinTimeSec,
    m_config.enableStructuralInvalidation);
    m_lifecycleManager.ConfigureLifecycle(m_config.enablePositionLifecycleManager,
    m_config.lifecycleBreakevenBufferPoints,
    m_config.lifecycleTrailingDistancePoints,
    (int)m_config.lifecycleTrailingStepPoints,
    m_config.lifecycleUseATRTrailing, m_config.lifecycleATRMultiplier);
    m_lifecycleManager.ConfigureAtrExits(m_config.lifecycleAtrBreakevenMult,
    m_config.lifecycleAtrTrailingMult,
    m_config.lifecycleAtrActivationMult);
    m_lifecycleManager.ConfigureMaxHoldTime(m_config.enableMaxHoldTime,
    m_config.maxHoldHoursIntraday,
    m_config.maxHoldHoursSwing,
    m_config.maxHoldOnlyIfLoss);
    m_lifecycleManager.ConfigureLossMinimization(m_config.lossGuardAdverseMomentumExit,
    m_config.lossGuardAdverseMomentumATRMultiplier,
    m_config.lossGuardConsecutiveLossLimit,
    m_config.lossGuardConsecutiveLossCooldownSec,
    m_config.lossGuardDailyLossCircuitBreakerPercent,
    m_config.lossGuardPositionLossLimitPercent);
    PrintFormat("[LOSS-GUARD] adverseMomentum=%s atrMult=%.2f | consecutiveLossLimit=%d cooldown=%ds | dailyBreaker=%.0f%% of the %.2f%% budget | positionLossLimit=%.0f%% of own SL | armed=%s",
                m_config.lossGuardAdverseMomentumExit ? "on" : "off",
                m_config.lossGuardAdverseMomentumATRMultiplier,
                m_config.lossGuardConsecutiveLossLimit, m_config.lossGuardConsecutiveLossCooldownSec,
                m_config.lossGuardDailyLossCircuitBreakerPercent, m_config.maxDailyRisk,
                m_config.lossGuardPositionLossLimitPercent,
                (m_config.lossGuardAdverseMomentumExit || m_config.lossGuardConsecutiveLossLimit > 0) ? "yes" : "no");
    // The loss guard's daily-loss circuit breaker compares realised losses against
    // maxDailyRisk x its own trigger percent; without this writer it could never arm.
    SUnifiedRiskConfig effectiveLifecycleRiskConfig;
    m_unifiedRiskManager.CopyRiskConfig(effectiveLifecycleRiskConfig);
    m_lifecycleManager.SetDailyRiskBudgetPercent(effectiveLifecycleRiskConfig.maxDailyRiskPercent);
    PrintFormat("[INIT] PositionLifecycleManager initialized (Blueprint R6a) | dailyRiskBudget=%.2f%% of equity",
                effectiveLifecycleRiskConfig.maxDailyRiskPercent);
    }
    else
    Print("[INIT] WARNING: PositionLifecycleManager initialization failed");

        ENUM_LOG_VERBOSITY diagVerbosity = (ENUM_LOG_VERBOSITY)m_config.logVerbosity;
        int diagLogLevel = (diagVerbosity >= VERBOSITY_VERBOSE) ? 3 : (diagVerbosity >= VERBOSITY_NORMAL) ? 2 : (diagVerbosity >= VERBOSITY_WARNING) ? 2 : (diagVerbosity >= VERBOSITY_ERRORS_ONLY) ? 1 : 0;
        if(!m_diagLogger.InitializeEx("MultiStrategyEA", "ORCHESTRATOR", diagLogLevel, 5))
        {
            Print("[DIAG-LOGGER] WARNING: Failed to initialize diagnostics logger");
        }
        else
        {
            PrintFormat("[DIAG-LOGGER] Initialized with verbosity=%s (component=ORCHESTRATOR)", EnumToString(diagVerbosity));
        }

if(m_diagnosticsManager.Initialize(&m_unifiedRiskManager, &m_riskTierManager, &m_compoundingTierManager, m_config.heartbeatInterval, (ENUM_LOG_VERBOSITY)m_config.logVerbosity))
{
    m_diagnosticsManager.SetScalpEngine(&m_scalpEngine);
    m_diagnosticsManager.SetFullMarginMode(&m_fullMarginMode);
    m_diagnosticsManager.SetSafeMode(&m_safeMode);
    m_diagnosticsManager.SetAIConfig(m_config.enableAIMode, m_config.enableNeuralNetwork, m_config.enableNNOnlineTraining,
                                                 m_config.enableTransformer, m_config.enableEnsemble, m_config.enableOnnxAI);
    m_diagnosticsManager.SetRiskTier(m_config.riskTier);
        if(m_config.enableSessionWeights)
        {
            m_diagnosticsManager.SetSessionWeightManager(&m_sessionWeightManager);
        }
                        if(m_config.enableSkewStepAnalyzer)
                        {
                            m_diagnosticsManager.SetSkewStepAnalyzer(&m_skewStepAnalyzer);
                        }
                        if(m_config.enableFamilyWeightMatrix)
                        {
                            m_diagnosticsManager.SetFamilyWeightMatrix(&m_familyWeightMatrix);
                        }
                        Print("[INIT] DiagnosticsManager initialized (Blueprint R6b)");
}
else
Print("[INIT] WARNING: DiagnosticsManager initialization failed");


for(int swIdx = 0; swIdx < m_managerCount; swIdx++)
{
    if(m_enterpriseManagerSymbols[swIdx] != "")
        m_spikeMonitor.RegisterSymbol(m_enterpriseManagerSymbols[swIdx]);
}
PrintFormat("[SPIKE-MONITOR] %d synthetic symbol(s) watched | velMult=%.1f | confirmWindows=%d | pauseSeconds=%d | action=pause_entries(open positions untouched)",
            m_spikeMonitor.GetRegisteredSymbolCount(),
            m_config.syntheticSpikeVelocityMultiplier,
            m_config.spikeConfirmWindows,
            m_config.syntheticSpikePauseSeconds);

if(m_config.enableAIMode)
{
    Print("[AI] Initializing AI subsystems...");

    if(!m_aiNextGenBrain.Initialize(Symbol(), Period()))
    {
        Print("[INIT] WARNING: NextGen AI Brain failed to initialize");
        m_aiBrainReady = false;
    }
else
{
    m_aiBrainReady = true;
    Print("[AI] Runtime AI voters are adapter-owned and registered per symbol");
}

if(!m_aiFeedback.Initialize(1000))
{
    Print("[WARNING] AIPerformanceFeedback failed to initialize");
    m_aiFeedbackReady = false;
}
else
{
    m_aiFeedbackReady = true;
    Print("[INIT] AIPerformanceFeedback initialized for AI model adaptation");
}

Print("[AI-DASHBOARD] AI Health Monitoring initialized");
}

if(m_config.enableScalpEngine)
{
    if(!m_scalpEngine.Initialize(&m_tradeManager, &m_unifiedRiskManager, &m_positionSizer, &m_riskTierManager))
    Print("[SCALP-ENGINE] WARNING: Failed to initialize");
else
{
    m_scalpEngine.SetMagicNumber(m_config.magicNumber);
    m_scalpEngine.SetAsyncMode(m_config.scalpAsyncMode);
    m_scalpEngine.SetMaxLatencyMs(m_config.scalpMaxLatencyMs);

    if(m_scalpCache.Initialize(m_enterpriseManagerSymbols, m_managerCount, PERIOD_M1))
    {
        m_scalpEngine.SetSignalCache(GetPointer(m_scalpCache));
        Print("[SCALP-CACHE] Fast-path dual-path architecture enabled");
    }
else
Print("[SCALP-CACHE] WARNING: Cache initialization failed");
}
}

if(m_config.spikeHunterEnabled)
{
    SSpikeHunterConfig spikeConfig;
    spikeConfig.velocityMultiplier       = m_config.spikeHunterVelocityMult;
    spikeConfig.minConsecutiveTicks      = m_config.spikeHunterMinConsecTicks;
    spikeConfig.consecutiveTickWindowMs  = m_config.spikeHunterConsecWindowMs;
    spikeConfig.atrCompressionRatio      = m_config.spikeHunterATRCompression;
    spikeConfig.atrPeriod                = 14;
    spikeConfig.atrSmaPeriod             = 50;
    spikeConfig.slAtrMultiplier          = m_config.spikeHunterSLAtrMult;
    spikeConfig.tpAtrMultiplier          = m_config.spikeHunterTPAtrMult;
    spikeConfig.maxSpikePositions        = m_config.spikeHunterMaxPositions;
    spikeConfig.cooldownMs               = m_config.spikeHunterCooldownMs;
    spikeConfig.spikeCooldownForLongTermMs = m_config.spikeHunterLongTermCooldownMs;
    // Engine band, not an asset offset: 9150 sat inside the Deriv family range (9000..9999), so a
    // spike-hunter order could share a magic with a crash-boom or volatility-index position.
    spikeConfig.magicOffset              = MAGIC_ENGINE_SPIKE;
    spikeConfig.enablePushAlerts         = m_config.spikeHunterPushAlerts;
    spikeConfig.alertThrottleSeconds     = m_config.spikeHunterAlertThrottle;
    spikeConfig.minConfluence            = m_config.spikeHunterMinConfluence;

    m_spikeFeedReady = false;
    m_spikeFeedSymbolCount = 0;
    m_spikeBrokerUtcOffsetSec = TimeCurrent() - TimeGMT();
    if(m_spikeHunter.Init(spikeConfig, (int)m_config.magicNumber, &m_positionSizer,
                          &m_unifiedRiskManager, &m_tradeManager))
    {
        ArrayResize(m_spikeTickCursors, m_managerCount);
        ArrayResize(m_spikeTickCursorCounts, m_managerCount);
        ArrayInitialize(m_spikeTickCursors, 0);
        ArrayInitialize(m_spikeTickCursorCounts, 0);
        m_spikeFeedSymbolCount = 0;
        for(int i = 0; i < m_managerCount; i++)
        {
            if(m_enterpriseManagerSymbols[i] != "" && m_spikeHunter.AddSymbol(m_enterpriseManagerSymbols[i]))
            {
                m_spikeFeedSymbolCount++;
                MqlTick latestTick;
                if(SymbolInfoTick(m_enterpriseManagerSymbols[i], latestTick))
                {
                    m_spikeTickCursors[i] = (ulong)latestTick.time_msc;
                    MqlTick startupTicks[];
                    int startupCount = CopyTicks(m_enterpriseManagerSymbols[i], startupTicks,
                                                 COPY_TICKS_ALL, 0, 256);
                    int latestTickCount = 1;
                    for(int startupIdx = startupCount - 1; startupIdx >= 0; startupIdx--)
                    {
                        if((ulong)startupTicks[startupIdx].time_msc != (ulong)latestTick.time_msc)
                            break;
                        latestTickCount++;
                    }
                    m_spikeTickCursorCounts[i] = latestTickCount;
                }
            }
        }
        m_spikeFeedReady = (m_spikeFeedSymbolCount > 0);
        Print("[SPIKE-HUNTER] Initialized with ", m_spikeFeedSymbolCount, " registered symbols",
              " | real broker tick feed ", m_spikeFeedReady ? "ENABLED" : "DISABLED",
              " | startup backlog excluded");
    }
else
Print("[SPIKE-HUNTER] Initialization FAILED");
}

if(m_config.multiAssetProfilerEnabled)
{
    Print("[MULTI-ASSET-PROFILER] Initializing multi-asset class auto-detection...");

    // Re-bind the shared global profiler to THIS instance BEFORE any consumer touches it: this
    // re-runs at runtime under multi-instance deployment, and a stale global is an invalid pointer.
    g_multiAssetProfiler = &m_multiAssetProfiler;

    for(int i = 0; i < m_managerCount; i++)
    {
        string sym = m_enterpriseManagerSymbols[i];
        if(sym == "") continue;

        SAssetProfile profile = m_multiAssetProfiler.GetProfile(sym);
        m_unifiedRiskManager.SetRiskPerTrade(sym, profile.riskPerTrade);
        m_unifiedRiskManager.SetMaxDrawdownForFamily(sym, (double)profile.maxDrawdownPercent);
        // Asset offset alone gave every forex symbol one magic, so per-symbol books could not be
        // separated by magic; the symbol slot is added here and CTradeManager ships it verbatim.
        m_tradeManager.SetMagicOffsetForSymbol(sym, profile.magicOffset + i * MAGIC_SYMBOL_MULTIPLIER);
        PrintFormat("[MULTI-ASSET-PROFILER] %s class=%s -> risk=%.2f%% maxDD=%d%% magic=+%d",
        sym, profile.className, profile.riskPerTrade, profile.maxDrawdownPercent,
        profile.magicOffset + i * MAGIC_SYMBOL_MULTIPLIER);
    }

    if(m_config.derivProfilerEnabled)
    {
        Print("[DERIV-PROFILER] Initializing Deriv asset family auto-detection...");
        CDerivAssetProfiler* derivProfiler = m_multiAssetProfiler.GetDerivProfiler();

        if(derivProfiler != NULL)
        {
            derivProfiler.SetLogFamilyDetection(m_config.logDerivFamilyDetection);
        }

        if(m_config.spikeHunterEnabled && derivProfiler != NULL)
                {
                    for(int i = 0; i < m_managerCount; i++)
                    {
                        string sym = m_enterpriseManagerSymbols[i];
                        if(sym == "") continue;
                        if(!IsSyntheticIndexSymbolName(sym)) continue;

                        SDerivProfile profile = derivProfiler.GetProfile(sym);
                        if(profile.enableSpikeHunter)
                        {
                            m_spikeHunter.SetFamilyOverrides(sym,
                            profile.spikeThreshold,
                            6,
                            profile.atrCompressionRatio,
                            profile.atrMultiplierSL,
                            profile.atrMultiplierTP,
                            // The family offset is deliberately not forwarded: 9000..9999 are consensus
                            // Deriv magics, so honouring it would re-collapse spike orders onto them.
                            MAGIC_ENGINE_SPIKE,
                            profile.spikeCooldownSec * 1000,
                            2);
                            PrintFormat("[DERIV-PROFILER] %s family=%s -> SpikeHunter overrides applied", sym, profile.familyName);
                        }
                    }
                }

                g_multiAssetProfiler = &m_multiAssetProfiler;

        if(m_config.gridRecoveryEnabled)
        {
            SGridRecoveryConfig gridConfig;
            gridConfig.gridFactorATR           = 0.25;
            gridConfig.maxGridLevels           = 8;
            gridConfig.progressionType         = GRID_PROGRESSION_MARTINGALE;
            gridConfig.progressionFactor       = 1.5;
            gridConfig.activationHurstThreshold = 0.45;
            gridConfig.atrPeriod               = 14;
            gridConfig.slAtrMultiplier         = 1.0;
            gridConfig.tpAtrMultiplier         = 0.5;
            gridConfig.magicOffset             = MAGIC_ENGINE_GRID;
            gridConfig.maxDrawdownPercent      = 10;
            gridConfig.cooldownMs              = 30000;

            if(m_gridRecovery.Init(gridConfig, (int)m_config.magicNumber, &m_positionSizer,
                                   &m_unifiedRiskManager, &m_tradeManager))
            {
                for(int i = 0; i < m_managerCount; i++)
                {
                    string sym = m_enterpriseManagerSymbols[i];
                    if(sym == "") continue;
                    if(!IsSyntheticIndexSymbolName(sym)) continue;

                    SDerivProfile profile = derivProfiler.GetProfile(sym);
                    if(profile.enableGridRecovery)
                    {
                        m_gridRecovery.AddSymbol(sym);
                        m_gridRecovery.SetFamilyConfig(
                        profile.gridFactorATR,
                        profile.maxGridLevels,
                        profile.gridProgressionFactor,
                        profile.atrMultiplierSL,
                        profile.atrMultiplierTP,
                        // Family offset not forwarded: it is a consensus Deriv magic, and the grid needs
                        // its own band plus a level slot.
                        MAGIC_ENGINE_GRID);
                        PrintFormat("[DERIV-PROFILER] %s family=%s -> GridRecovery enabled", sym, profile.familyName);
                    }
                }
                m_gridRecovery.RecoverOpenGridLevels();
                Print("[GRID-RECOVERY] Initialized for mean-reversion families",
              " | PARKED: not wired into the tick loop (documented-dormant; ProcessTick has no caller)");
            }
        else
        Print("[GRID-RECOVERY] Initialization FAILED");
    }

    if(m_config.atrScalpingEnabled)
    {
        SATRScalpingConfig scalpConfig;
        scalpConfig.atrPeriod              = 14;
        scalpConfig.emaFastPeriod          = 5;
        scalpConfig.emaSlowPeriod          = 13;
        scalpConfig.rsiPeriod              = 7;
        scalpConfig.spreadMaxATRRatio      = 0.30;
        scalpConfig.slAtrMultiplier        = 2.0;
        scalpConfig.tpAtrMultiplier        = 2.5;
        // 7000 is ASSET_FOREX's offset, so this engine's positions were indistinguishable from
        // forex consensus entries by magic.
        scalpConfig.magicOffset            = MAGIC_ENGINE_ATR_SCALP;
        scalpConfig.maxPositions           = 3;
        scalpConfig.cooldownMs             = 30000;
        scalpConfig.spikeWindowAvoidMinutes = 5;

        if(m_atrScalping.Init(scalpConfig, (int)m_config.magicNumber, &m_positionSizer,
                              &m_unifiedRiskManager, &m_tradeManager))
        {
            for(int i = 0; i < m_managerCount; i++)
            {
                string sym = m_enterpriseManagerSymbols[i];
                if(sym == "") continue;
                if(!IsSyntheticIndexSymbolName(sym)) continue;

                SDerivProfile profile = derivProfiler.GetProfile(sym);
                if(profile.family == DERIV_JUMP || profile.family == DERIV_DEX || profile.family == DERIV_HYBRID)
                {
                    int spikeIntervalSec = 0;
                    if(profile.family == DERIV_JUMP) spikeIntervalSec = 1200;
                    else if(profile.family == DERIV_DEX)
                    {
                        if(StringFind(sym, "900") >= 0) spikeIntervalSec = 900;
                        else if(StringFind(sym, "1500") >= 0) spikeIntervalSec = 1500;
                        else if(StringFind(sym, "2600") >= 0) spikeIntervalSec = 2600;
                    else spikeIntervalSec = 900;
                }
                m_atrScalping.AddSymbol(sym, spikeIntervalSec);
                PrintFormat("[DERIV-PROFILER] %s family=%s -> ATRScalping enabled (spikeInterval=%ds)",
                sym, profile.familyName, spikeIntervalSec);
            }
        }
        Print("[ATR-SCALP] Initialized for between-spike families",
              " | PARKED: not wired into the tick loop (documented-dormant; ProcessTick has no caller)");
    }
else
Print("[ATR-SCALP] Initialization FAILED");
}
}

// GridRecovery and ATRScalping still have no tick-loop caller. SpikeHunter is driven separately
// from bounded broker tick history, so it must not be reported as parked.
string parkedEngines = "";
if(m_config.gridRecoveryEnabled)
parkedEngines += (parkedEngines == "" ? "" : ", ") + "GRID-RECOVERY (InpGridRecoveryEnabled)";
if(m_config.atrScalpingEnabled)
parkedEngines += (parkedEngines == "" ? "" : ", ") + "ATR-SCALP (InpATRScalpingEnabled)";
if(m_config.spikeHunterEnabled && !m_spikeFeedReady)
    parkedEngines += (parkedEngines == "" ? "" : ", ") + "SPIKE-HUNT (initialization or symbol registration failed)";
string tickLoopDrivers = m_config.enableScalpEngine ? "FAST-SCALP" : "none";
if(m_spikeFeedReady && m_spikeFeedSymbolCount > 0)
    tickLoopDrivers = tickLoopDrivers == "none" ? "SPIKE-HUNT" : tickLoopDrivers + "+SPIKE-HUNT";
PrintFormat("[ENGINE-STATUS] tick-loop drivers: %s | initialized but parked, no ProcessTick caller, opens zero trades: %s",
            tickLoopDrivers, parkedEngines == "" ? "none" : parkedEngines);

m_diagnosticsManager.SetDerivProfiler(m_multiAssetProfiler.GetDerivProfiler());
m_diagnosticsManager.SetMultiAssetProfiler(&m_multiAssetProfiler);
string profilerSymbols[];
ArrayResize(profilerSymbols, m_managerCount);
for(int i = 0; i < m_managerCount; i++)
profilerSymbols[i] = m_enterpriseManagerSymbols[i];
m_diagnosticsManager.SetSymbols(profilerSymbols, m_managerCount);

g_multiAssetProfiler = &m_multiAssetProfiler;

Print("[MULTI-ASSET-PROFILER] Batch 103 initialization complete");
}
return true;
}

private:

// Emits a uniform [INIT-FAIL] diagnostic for a missing dependency; returns whether it was present.
bool RequireDependency(const bool isPresent, const string managerName, const string depName)
{
    if(isPresent)
        return true;

    PrintFormat("[INIT-FAIL] EAOrchestrator: %s missing dependency %s", managerName, depName);
    CJsonLogger::LogError("EAOrchestrator",
                          StringFormat("%s missing dependency %s", managerName, depName),
                          "INIT_DEPENDENCY_MISSING");
    return false;
}

// Centralized dependency-wiring pass plus init-time validation: every cross-manager
// SetDependencies/SetManagers call lives here.
// Ordering: MUST run after m_registryAggregator.Initialize() (so GetNeuralNetRegistry() is live)
// and after InitializeSubsystems()/InitializeComponents(); called exactly once, at the end of Initialize().
// Sets m_dependenciesValid only when every required dependency is non-NULL; otherwise OnInit fails.
void WireAndValidateDependencies()
{
    m_dependenciesValid = false;

    // Risk/sizer/trade/analytics/attribution/position managers are value sub-objects, so
    // GetPointer() yields a stable pointer. Only the Deriv profiler and the neural-net registry
    // (owned by the registry aggregator) are genuinely nullable.
    CUnifiedRiskManager*      riskManager     = GetPointer(m_unifiedRiskManager);
    CPositionSizer*           positionSizer   = GetPointer(m_positionSizer);
    CTradeManager*            tradeManager    = GetPointer(m_tradeManager);
    CPerformanceAnalytics*    perfAnalytics   = GetPointer(m_performanceAnalytics);
    CTradeAttributionManager* attributionMgr  = GetPointer(m_attributionManager);
    CPositionManager*         positionManager = GetPointer(m_positionManager);
    CDerivAssetProfiler*      derivProfiler   = m_multiAssetProfiler.GetDerivProfiler();
    CNeuralNetRegistry*       neuralRegistry  = m_registryAggregator.GetNeuralNetRegistry();

    // CandidateBuilder: none of these deps are set by its Initialize(), so they must be wired here.
    m_candidateBuilder.SetDependencies(riskManager, positionSizer, tradeManager,
                                       perfAnalytics);

    // TradeExecutor: same rule - its Initialize() sets none of these deps.
    m_tradeExecutor.SetDependencies(tradeManager, riskManager, attributionMgr,
                                    positionManager, neuralRegistry);
    m_tradeExecutor.SetFitLotToApprovedRisk(m_config.fitLotToApprovedRisk);

    // SetPositionManager takes a reference, so pass the sub-object directly.
    m_attributionManager.SetPositionManager(m_positionManager);

    // Both flags were written by inputs whose setters no caller reached, so the struct defaults ran: the
    // [NN-DIAG] summary printed and the self-test never existed. Fed from the inputs now, and the test is
    // callable because something finally calls it.
    m_attributionManager.SetNNDiagnosticsEnabled(m_config.enableNNAttributionDiagnostics);
    m_attributionManager.SetRunSelfTest(m_config.runNNAttributionSelfTest);
    m_attributionManager.RunNNAttributionSelfTest();

    // Lifecycle manager gets the per-symbol enterprise managers, only once it is up.
    if(m_lifecycleManager.IsInitialized())
    {
        m_lifecycleManager.SetManagers(m_enterpriseManagers, m_enterpriseManagerSymbols,
                                       ArraySize(m_enterpriseManagers));
    }

    // DiagnosticsManager takes the per-symbol enterprise managers (consensus diagnostics).
    m_diagnosticsManager.SetManagers(m_enterpriseManagers, ArraySize(m_enterpriseManagers));

    // Every check runs (no short-circuit) so a misconfigured build reports ALL missing deps at once.
    bool ok = true;

    ok = RequireDependency(riskManager     != NULL, "CandidateBuilder", "CUnifiedRiskManager")   && ok;
    ok = RequireDependency(positionSizer   != NULL, "CandidateBuilder", "CPositionSizer")        && ok;
    ok = RequireDependency(tradeManager    != NULL, "CandidateBuilder", "CTradeManager")         && ok;
    ok = RequireDependency(perfAnalytics   != NULL, "CandidateBuilder", "CPerformanceAnalytics") && ok;
    ok = RequireDependency(derivProfiler   != NULL, "CandidateBuilder", "CDerivAssetProfiler")   && ok;

    ok = RequireDependency(tradeManager    != NULL, "TradeExecutor", "CTradeManager")            && ok;
    ok = RequireDependency(attributionMgr  != NULL, "TradeExecutor", "CTradeAttributionManager") && ok;
    ok = RequireDependency(positionManager != NULL, "TradeExecutor", "CPositionManager")         && ok;
    ok = RequireDependency(neuralRegistry  != NULL, "TradeExecutor", "CNeuralNetRegistry")       && ok;

    ok = RequireDependency(positionManager != NULL, "TradeAttributionManager", "CPositionManager") && ok;

    // These two take the enterprise manager array rather than individual collaborators.
    ok = RequireDependency(ArraySize(m_enterpriseManagers) > 0,
                           "PositionLifecycleManager", "EnterpriseManagers[]") && ok;
    ok = RequireDependency(ArraySize(m_enterpriseManagers) > 0,
                           "DiagnosticsManager", "EnterpriseManagers[]") && ok;

    if(!ok)
    {
        Print("[INIT-FAIL] EAOrchestrator: dependency validation FAILED - EA will not start");
        CJsonLogger::LogError("EAOrchestrator",
                              "Dependency validation failed - initialization aborted",
                              "INIT_DEPENDENCY_VALIDATION_FAILED");
        m_dependenciesValid = false;
        return;
    }

    m_dependenciesValid = true;
    Print("[INIT] EAOrchestrator: all manager dependencies wired and validated");
}

public:

bool InitializeComponents()
{
    m_signalGenerator.Initialize(m_enterpriseManagers, m_enterpriseManagerSymbols, m_managerCount, &m_consensusCache);
    // Both numbers were constants the operator had no way to set: the scan budget duplicated the
    // literal 8 while InpMaxSignalEvaluationsPerCycle reached nothing, and the dormancy park was a
    // fixed 30-minute blackout earned by three bars of whatever timeframe the chart runs on.
    m_signalGenerator.SetScanPolicy(m_config.maxSignalEvaluationsPerCycle,
                                    m_config.dormancyStrikeBars,
                                    m_config.dormancyCooldownMinutes);
    Print("[INIT] SignalGenerator initialized");

    m_candidateBuilder.SetSyntheticDriftOnly(m_config.syntheticDriftOnly);
    if(!m_candidateBuilder.Initialize(&m_positionSizer, &m_unifiedRiskManager))
    {
        Print("[CRITICAL] CandidateBuilder initialization FAILED");
        return false;
    }
    Print("[INIT] CandidateBuilder initialized");

    // Configure() must be called explicitly or the per-symbol position cap stays at 0.
    // Safe mode's noStacking is enforced through this cap rather than a second counting gate:
    // CheckSymbolPositionLimit already owns "how many positions may this symbol hold".
    int safeModeMaxPositionsPerSymbol = m_config.maxPositionsPerSymbol;
    if(m_config.riskTier == RISK_TIER_CONSERVATIVE && m_safeMode.IsInitialized()
       && m_safeMode.GetConfig().noStacking)
    {
        safeModeMaxPositionsPerSymbol = 1;
        PrintFormat("[SAFE-MODE] noStacking enforced through the per-symbol position cap | max_positions_per_symbol %d -> 1",
                    m_config.maxPositionsPerSymbol);
    }
    m_candidateBuilder.Configure(2.0, 1.5,
                                 0.15, m_config.aiDrawdownSizingLimit,
                                 true, safeModeMaxPositionsPerSymbol,
                                 m_config.aiStandaloneMinConfidence);
    m_candidateBuilder.ConfigureStopGeometry(m_config.stopAtrTimeframe,
                                             m_config.swingSnapAtrMin, m_config.swingSnapAtrMax,
                                             m_config.swingSnapBufferPips, m_config.swingSnapLookbackBars);
    PrintFormat("[STOP-GEOMETRY] atrTf=%d (0=chart,1=H1) | swingSnap=%s min=%.2f max=%.2f buffer=%.1f bars=%d | exitATR be=%.2f trail=%.2f act=%.2f",
                m_config.stopAtrTimeframe,
                ((m_config.swingSnapAtrMin > 0.0 && m_config.swingSnapAtrMax > 0.0) ? "ON" : "off"),
                m_config.swingSnapAtrMin, m_config.swingSnapAtrMax,
                m_config.swingSnapBufferPips, m_config.swingSnapLookbackBars,
                m_config.lifecycleAtrBreakevenMult, m_config.lifecycleAtrTrailingMult,
                m_config.lifecycleAtrActivationMult);

    Print("[INIT] TradeExecutor initialized");

    // Resolve() is called for every candidate regardless of this input; it gated only this log line.
    PrintFormat("[AUTHORITY-GATE] live authority resolver ACTIVE on every risk-approved candidate | InpEnableLiveAuthorityGate=%s is not consulted by the sizing path",
                m_config.enableLiveAuthorityGate ? "true" : "false");

    PrintFormat("[ENTRY-BOUNDS] maxSendsPerCycle=%d | maxPositionsTotal=%d (positions at cycle start + sends this cycle) | minSecondsBetweenTrades=%d (measured once per cycle)",
                MathMax(1, m_config.maxTradeSendsPerCycle), m_config.maxPositionsTotal, m_config.minSecondsBetweenTrades);

    // No dependencies left to hand over: Initialize took a trade manager, a regime engine, a tier manager,
    // a safe-mode pointer and the magic number, and nothing that received them was ever read.
    Print("[INIT] PositionManager registry ready | position-state + prediction maps, no exit authority");

    m_signalDiagnostics = new CSignalDiagnostics();
    if(m_signalDiagnostics != NULL)
    {
        if(m_signalDiagnostics.Initialize(10000, 3))
        {
            Print("[INIT] SignalDiagnostics initialized");
            CMathematicalEngineRegistry* mathReg = m_registryAggregator.GetMathRegistry();
            if(mathReg != NULL)
            {
                mathReg.SetSignalDiagnostics(m_signalDiagnostics);
                if(m_config.pipelineEngineRegistry)
                    mathReg.InitializePipelineEngines(m_enterpriseManagerSymbols, m_managerCount);
            }
        }
    else
    {
        Print("[WARNING] SignalDiagnostics initialization failed");
        delete m_signalDiagnostics;
        m_signalDiagnostics = NULL;
    }
}

// Math engines are registered with the math registry once deferred per-symbol
// creation completes in OnTimer: registering here would store NULL pointers
// because engines are created per symbol, after OnInit returns.

if(m_config.enableAIMode && (m_config.enableNeuralNetwork || m_config.enableTransformer ||
m_config.enableEnsemble || m_config.enableOnnxAI))
{
    // NNs are owned by adapters registered with the strategy managers; the neural-net registry
    // manages them internally via GetOrCreateNeuralNet.
}

// Drawing managers are registered with the drawing registry once deferred per-symbol
// creation completes in OnTimer: the array is still empty here.

// Do NOT call CStrategyRegistry::Initialize()/Reset() here: it wipes the descriptors populated
// by BuildStrategyRegistry(), orphans every manager's view and leaves all strategies disabled.

return true;
}

bool InitializeEnterpriseManagers()
{
    // Deferred init runs from symbol 0 on every (re)initialization.
    m_deferredInitEnabled = false;
    m_deferredInitNextSymbol = 0;
    m_deferredInitLastTime = 0;

    if(m_managerCount <= 0)
    {
        Print("[ERROR] No symbols to initialize enterprise managers for");
        return false;
    }

    // Pre-allocates the per-symbol engine arrays (resize + NULL-init + cursor reset)
    m_mathEngineHub.Reserve(m_managerCount);

    int managerInitCount = 0;
    CStrategyRegistry* stratReg = m_registryAggregator.GetStrategyRegistry();
    for(int i = 0; i < m_managerCount; i++)
    {
        string symbol = m_enterpriseManagerSymbols[i];
        if(symbol == "") continue;

        bool globalStrategyFlags[];
        BuildStrategyFlags(globalStrategyFlags);
        bool symbolStrategyFlags[];
        BuildStrategyFlagsForSymbol(symbol, globalStrategyFlags, symbolStrategyFlags);

        if(CountEffectiveIndicatorStrategiesForSymbol(symbolStrategyFlags) <= 0 &&
        stratReg != NULL && stratReg.GetEligibleAICount() <= 0)
        {
            Print("[ENTERPRISE] Skipping ", symbol, " because no strategies remain after symbol-class profiling.");
            continue;
        }

        if(InitializeEnterpriseManagerForSymbol(symbol, symbolStrategyFlags, i))
        managerInitCount++;
    else
    {
        PrintFormat("[ENTERPRISE] ERROR: Failed to initialize manager for %s, rolling back %d managers", symbol, managerInitCount);
        ReleaseEnterpriseManagers();
        return false;
    }
}

if(managerInitCount <= 0 || ArraySize(m_enterpriseManagers) <= 0)
{
    Print("[CRITICAL] Failed to initialize any Enterprise Strategy Manager.");
    return false;
}

// The magic ownership window is sized once the universe is known, then asserted before it is
// trusted: orders ship with an asset-class offset of up to 9999 (CDerivAssetProfiler::DERIV_UNKNOWN),
// so a window sized only by symbolCount*100 would exclude every position this EA opens.
int symbolCount = ArraySize(m_enterpriseManagerSymbols);
ConfigureMagicOwnership(m_config.magicNumber, symbolCount);
long magicRangeMax = g_magicMax;
m_tradeManager.SetMagicRangeMax(magicRangeMax);

int maxShippedOffset = 0;
int engineBandCollisions = 0;
for(int ms = 0; ms < symbolCount; ms++)
{
    if(m_enterpriseManagerSymbols[ms] == "") continue;
    int off = m_multiAssetProfiler.GetMagicOffset(m_enterpriseManagerSymbols[ms])
              + ms * MAGIC_SYMBOL_MULTIPLIER;
    if(CMagicRange::IsEngineReservedOffset(off))
    {
        PrintFormat("[MAGIC-LAYOUT] FATAL: %s would ship base +%d, inside an engine band (%d..%d) - refusing to trade",
                    m_enterpriseManagerSymbols[ms], off,
                    MAGIC_ENGINE_FAST_SCALP, MAGIC_ENGINE_FAST_SCALP + MAGIC_ENGINE_BAND_SPAN - 1);
        engineBandCollisions++;
    }
    if(off > maxShippedOffset) maxShippedOffset = off;
}
if(engineBandCollisions > 0)
{
    PrintFormat("[CRITICAL] Magic layout collides with an engine band - only a zero asset offset (ASSET_UNIVERSAL) reaches it, so those symbols must stay below slot %d",
                MAGIC_ENGINE_FAST_SCALP / MAGIC_SYMBOL_MULTIPLIER);
    return false;
}
PrintFormat("[MAGIC-LAYOUT] consensus=base+assetOffset+symbolIndex*%d (max +%d) | fastScalp=+%d | atrScalp=+%d | grid=+%d+level | spike=+%d",
            MAGIC_SYMBOL_MULTIPLIER, maxShippedOffset, MAGIC_ENGINE_FAST_SCALP,
            MAGIC_ENGINE_ATR_SCALP, MAGIC_ENGINE_GRID, MAGIC_ENGINE_SPIKE);
if(!ValidateMagicOwnershipCoverage(m_config.magicNumber, maxShippedOffset))
{
    Print("[CRITICAL] Magic ownership window does not cover the offsets this EA ships with - refusing to trade");
    return false;
}
for(int mi = 0; mi < ArraySize(m_enterpriseManagers); mi++)
{
    if(m_enterpriseManagers[mi] != NULL)
    {
        m_enterpriseManagers[mi].SetManagedMagicRangeMax((long)magicRangeMax);
        m_enterpriseManagers[mi].SetAttributionManager(&m_attributionManager);
        // Profilers drive asset-class-based engine weighting
        if(m_config.multiAssetProfilerEnabled)
        {
            m_enterpriseManagers[mi].SetDerivProfiler(m_multiAssetProfiler.GetDerivProfiler());
            m_enterpriseManagers[mi].SetMultiAssetProfiler(&m_multiAssetProfiler);
            m_enterpriseManagers[mi].ApplyAssetClassEngineWeights(m_enterpriseManagerSymbols[mi]);
            m_enterpriseManagers[mi].SetFamilyWeightMatrix(&m_familyWeightMatrix);
        }

    }
}
// Which sizing modifiers can actually change a lot, stated at init: VPIN needs the filters registered
// above, and Bayesian Kelly needs a trade-result feed it does not have yet.
PrintFormat("[SIZING-CHAIN] modifiers=%s | vpin_filters=%d | kelly=inert(no UpdateTradeResult caller) | vol_targeting=inert(InpEnableVolTargeting feeds a measured scalar no lot reads)",
            m_positionSizer.DescribeModifiers(),
            m_positionSizer.VPINFilterCount());
if(m_config.logLevel >= 2)
PrintFormat("[MAGIC-RANGE] base=%I64d | symbols=%d | range_max=%I64d | encoding=BASE+assetOffset+symbolIndex*%d for consensus, engine bands below 7000",
m_config.magicNumber, symbolCount, magicRangeMax, MAGIC_SYMBOL_MULTIPLIER);

return true;
}

bool InitializeEnterpriseManagerForSymbol(const string symbol, bool& strategyFlags[], int assignIndex)
{
    string symbolClass = GetInstrumentExecutionProfileName(symbol);
    string symbolProfile = GetSymbolStrategyProfileLabel(symbol, strategyFlags);
    bool syntheticLeanProfile = UseSyntheticLeanRosterProfile(symbol, strategyFlags);
    SignalFilterSettings filters;
    CEnterpriseStrategyManager* manager = new CEnterpriseStrategyManager();
    if(manager == NULL)
    {
        Print("[ERROR] Failed to allocate Enterprise Strategy Manager for ", symbol);
        return false;
    }

    if(!manager.Initialize(symbol, (ENUM_TIMEFRAMES)Period(), m_config.useSignalPipeline,
    &m_tradeManager, &m_positionSizer, &m_unifiedRiskManager, (long)m_config.magicNumber))
    {
        Print("[ERROR] Failed to initialize Enterprise Strategy Manager for ", symbol);
        delete manager;
        return false;
    }

    // Inject the strategy registry into the manager (not the global singleton)
    manager.SetStrategyRegistry(m_registryAggregator.GetStrategyRegistry());

    if(m_config.useSignalPipeline)
    {
        filters.trend.enabled = !(m_config.useSymbolClassProfiles && IsSyntheticIndexSymbolName(symbol));
        filters.volatility.enabled = true;
        filters.liquidity.enabled = m_config.enableLiquidityFilter;
        filters.structure.enabled = m_config.enableStructureFilter;
        filters.session.enableTimeFilter = true;
        filters.session.enableSessionFilter = true;
        filters.session.allowSyntheticOffHours = m_config.allowSyntheticOffHours;
        filters.session.tradeLondonSession = true;
        filters.session.tradeNewYorkSession = true;
        filters.session.tradeTokyoSession = true;
        filters.confidence.minConfidence = MathMax(0.0, MathMin(1.0, m_config.pipelineMinConfidence));

        // Safe mode raises the minimum confidence floor
        if(m_config.riskTier == RISK_TIER_CONSERVATIVE && m_safeMode.IsInitialized())
        filters.confidence.minConfidence = MathMax(filters.confidence.minConfidence, m_safeMode.GetConfig().minConfidence);
        filters.confidence.intrabarConfidenceCap = MathMax(0.0, m_config.pipelineIntrabarConfidenceCap);
        filters.regimeCostGate.enabled = m_config.pipelineEnableRegimeCostGate;
        filters.regimeCostGate.maxSpreadToAtrRatio = MathMax(0.01, m_config.pipelineMaxSpreadToAtrRatio);
        filters.regimeCostGate.spreadShockCooldownSeconds = MathMax(5, m_config.pipelineSpreadShockCooldownSec);
        filters.regimeCostGate.maxEntryRangeZScore = MathMax(0.5, m_config.pipelineLateEntryZScoreLimit);
        filters.volatility.maxVolatility = m_config.maxVolatility;
        filters.trend.minStrength = (int)m_config.minTrendStrength;
        manager.SetPipelineFilters(filters);

        CUnifiedSignalPipeline* pipeline = manager.GetPipeline();
        if(pipeline != NULL)
        {
            // Engine-backed filters remain opt-in until paired cold-window tests validate their additional vetoes.
            CMathematicalEngineRegistry* mathRegistry =
                (m_config.pipelineEngineRegistry ? m_registryAggregator.GetMathRegistry() : NULL);
            pipeline.SetMathRegistry(mathRegistry);

            CTrendEngine* trendEngine = pipeline.GetTrendEngine(symbol);
            if(trendEngine != NULL)
            trendEngine.SetReadinessReuseTtlSeconds(m_config.readinessReuseTtlSeconds);

            CRegimeEngine* regimeEngine = pipeline.GetRegimeEngine(symbol);
            if(regimeEngine != NULL)
            regimeEngine.SetSnapshotReuseTtlSeconds(m_config.readinessReuseTtlSeconds);

            if(m_config.enableSessionWeights)
            pipeline.SetSessionWeightManager(&m_sessionWeightManager);

            PrintFormat("[PIPELINE-ENGINES] %s | registry=%s | trend/vol/liq/struct/regimeCost=%s | readinessTTL=%s",
                        symbol,
                        mathRegistry != NULL ? "bound" : "unbound",
                        mathRegistry != NULL ? "consulted" : "inert(pass-through)",
                        mathRegistry != NULL ? "applied" : "not-applied");
        }
    }

    int minLiveVoters = MathMax(1, m_config.minLiveVoters);
    double quorumThreshold = MathMax(0.0, MathMin(1.0, m_config.quorumThreshold));
    manager.SetMinQuorum(minLiveVoters);
    manager.SetIntrabarMinQuorum(minLiveVoters);
    manager.SetQuorumThreshold(quorumThreshold);
    manager.SetConflictDeadband(MathMax(0.0, MathMin(0.50, m_config.consensusConflictDeadband)));
    manager.SetMinReadyWeightRatio(MathMax(0.10, MathMin(1.0, m_config.consensusMinReadyWeightRatio)));
    double inputSupportFloorNewBar = MathMax(0.05, MathMin(1.0, m_config.consensusSupportFloorNewBar));
    double inputSupportFloorIntrabar = MathMax(0.05, MathMin(1.0, m_config.consensusSupportFloorIntrabar));
    manager.SetSupportFloors(inputSupportFloorNewBar, inputSupportFloorIntrabar);
    manager.SetIntrabarDynamicQuorumEnabled(m_config.intrabarDynamicQuorumEnabled);

    // Per-symbol loss-streak breaker policy (0 = off). Pushed here because this loop already walks every per-symbol
    // manager once, and the streak itself lives on that manager - the symbol is the instance.
    manager.SetSymbolLossStreakPolicy(MathMax(0, m_config.symbolLossStreakLimit),
                                      MathMax(0, m_config.symbolLossStreakCooldownMin) * 60);

    // The lone-voter confidence floor is the gate that decided every reject in the measured window
    // (103 of 103), so it is carried from config instead of living only in a #define: an A/B of 0.70 vs
    // 0.65 needs a rebuild otherwise, and a floor that cannot be varied cannot be measured.
    manager.SetSingleVoterFloor(MathMax(0.50, MathMin(0.95, m_config.singleVoterFloor)));

    // The profile owns min quorum, quorum threshold, both support floors and the intrabar dynamic-quorum
    // switch, and runs after the setters so InpQuorumProfile wins over those four inputs. enforced= applies
    // MIN_CONSENSUS_VOTERS on top; the per-decision number is [CONSENSUS-QUORUM] minVoters=.
    manager.ApplyQuorumProfile(m_config.quorumProfile);

    // safe mode is an override that may only tighten, and ApplyQuorumProfile has just
    // written the profile's own floor, so the clamp belongs after it. minConfluence has no
    // consensus knob to tighten and is not enforced.
    if(m_config.riskTier == RISK_TIER_CONSERVATIVE && m_safeMode.IsInitialized())
    {
        SSafeModeConfig sm = m_safeMode.GetConfig();
        int votersAfterProfile = MathMax(1, manager.GetMinQuorum());
        manager.SetMinQuorum(MathMax(votersAfterProfile, sm.minVoters));
        manager.SetIntrabarMinQuorum(MathMax(1, MathMax(manager.GetIntrabarMinQuorum(), sm.minVoters)));
        double thrAfterProfile = manager.GetQuorumThreshold();
        manager.SetQuorumThreshold(MathMax(thrAfterProfile, sm.minQuorumThreshold));
        filters.regimeCostGate.maxSpreadToAtrRatio =
            MathMax(0.01, MathMin(filters.regimeCostGate.maxSpreadToAtrRatio, sm.maxSpreadATRRatio));
        manager.SetPipelineFilters(filters);
    }

    string profileName = "BALANCED";
    if(m_config.quorumProfile == CEnterpriseStrategyManager::QUORUM_CONSERVATIVE)
        profileName = "CONSERVATIVE";
    else if(m_config.quorumProfile == CEnterpriseStrategyManager::QUORUM_AGGRESSIVE)
        profileName = "AGGRESSIVE";
    PrintFormat("[QUORUM-PRECEDENCE] %s | profile=%s | minQuorum input=%d stored=%d enforced=%d | intrabarMinQuorum input=%d stored=%d enforced=%d | quorumThreshold input=%.2f -> manager=%.2f | supportFloor_newbar input=%.2f -> manager=%.2f | supportFloor_intrabar input=%.2f -> manager=%.2f | intrabarDynamicQuorum input=%s -> manager=%s",
                symbol,
                profileName,
                minLiveVoters, manager.GetMinQuorum(), manager.GetEnforcedMinVoters(false),
                minLiveVoters, manager.GetIntrabarMinQuorum(), manager.GetEnforcedMinVoters(true),
                quorumThreshold, manager.GetQuorumThreshold(),
                inputSupportFloorNewBar, manager.GetSupportFloorNewBar(),
                inputSupportFloorIntrabar, manager.GetSupportFloorIntrabar(),
                m_config.intrabarDynamicQuorumEnabled ? "true" : "false",
                manager.IsIntrabarDynamicQuorumEnabled() ? "true" : "false");

    // The lone-voter bar is the only consensus constant that was not printed at init, so a run could not
    // say which floor it was judged against. Printed with its clamped value, not the raw input.
    PrintFormat("[CONSENSUS-VOTER-FLOOR] %s | singleVoterFloor=%.2f | rejects below this number print single voter confidence < floor",
                symbol, manager.GetSingleVoterFloor());

    // The arms below are the validator's only configuration call site: before it they ran on
    // constructor defaults - OFI/VPIN off whatever the inputs said, floors 0.72/0.75 not 0.70/0.68.
    // The spread cutoff must not come straight from config: the 200-point default sits below synthetic
    // spreads of 1,727-11,140 points and would veto the whole synthetic book, so floor it at entry spread.
    // Batch 300e: the global entry-spread max is a disaster-quote guard, not a per-instrument policy. Boom 1000
    // quotes ~17,185 points permanently, so it needs its own limit while every other symbol keeps the global one.
    // `InpSymbolHardSpreadOverridesCsv` is `Symbol=Points` pairs; unmatched or unparsable entries are ignored and
    // the global limit stands (fail-closed).
    double symbolEntrySpreadLimit = m_config.maxEntrySpreadPoints;
    if(StringLen(m_config.symbolHardSpreadOverridesCsv) > 0)
    {
        string overridePairs[];
        int pairCount = StringSplit(m_config.symbolHardSpreadOverridesCsv, ',', overridePairs);
        for(int pairIndex = 0; pairIndex < pairCount; pairIndex++)
        {
            string kv[];
            if(StringSplit(overridePairs[pairIndex], '=', kv) != 2)
                continue;
            string overrideSymbol = kv[0];
            StringTrimLeft(overrideSymbol);
            StringTrimRight(overrideSymbol);
            if(StringCompare(overrideSymbol, symbol, false) != 0)
                continue;
            double overridePoints = StringToDouble(kv[1]);
            if(overridePoints > 0.0)
                symbolEntrySpreadLimit = MathMax(symbolEntrySpreadLimit, overridePoints);
        }
    }

    double validatorHardSpreadCutoff = MathMax(m_config.hardSpreadCutoffPoints, symbolEntrySpreadLimit);
    const bool volumeEnginesAllowed =
        !COrchestratorSymbolClassifier::IsSyntheticIndexSymbolName(symbol);
    const bool effectiveOFI = m_config.enableOFIProxy && volumeEnginesAllowed;
    const bool effectiveVPIN = m_config.enableVPINFilter && volumeEnginesAllowed;
    manager.SetValidatorConfig(MathMax(0.0, MathMin(1.0, m_config.validatorIntrabarMinQuality)),
                               MathMax(0.0, MathMin(1.0, m_config.validatorNewBarMinQuality)),
                               validatorHardSpreadCutoff,
                               effectiveOFI,
                               effectiveVPIN,
                               VALIDATOR_BASE_SPREAD_ATR_RATIO,
                               VALIDATOR_SYNTHETIC_SPREAD_ATR_RATIO,
                               m_config.atrCrisisRatioThreshold,
                               m_config.atrCrisisRatioThresholdSynthetic,
                               m_config.atrCrisisRatioThresholdVolatility,
                               m_config.atrCrisisRatioThresholdDefault);
    PrintFormat("[VALIDATOR-CONFIG] %s | quality_newbar=%.3f quality_intrabar=%.3f | hard_spread_cutoff=%.1fpts (input=%.1f entry_max=%.1f symbol_limit=%.1f) | OFI=%s VPIN=%s | spread_atr=%.2f/%.2f",
                symbol,
                MathMax(0.0, MathMin(1.0, m_config.validatorNewBarMinQuality)),
                MathMax(0.0, MathMin(1.0, m_config.validatorIntrabarMinQuality)),
                validatorHardSpreadCutoff,
                m_config.hardSpreadCutoffPoints,
                m_config.maxEntrySpreadPoints,
                symbolEntrySpreadLimit,
                effectiveOFI ? "ON" : "OFF",
                effectiveVPIN ? "ON" : "OFF",
                VALIDATOR_BASE_SPREAD_ATR_RATIO,
                VALIDATOR_SYNTHETIC_SPREAD_ATR_RATIO);
    PrintFormat("[ENTERPRISE-CONFIG] %s | class=%s | profile=%s | trend_filter=%s | quorum_threshold=%.2f | min_live_voters=%d | support_floor_newbar=%.2f | support_floor_intrabar=%.2f | intrabar_dynamic_quorum_input=%s | pipeline_min_conf=%.2f | validator_arms=spread_cutoff+exogenous_atr+quality+ofi+vpin | quality_floor_newbar=%.2f quality_floor_intrabar=%.2f | deadlock_diag_interval=%ds | intrabar_conf_cap=%.2f",
    symbol,
    symbolClass,
    symbolProfile,
    filters.trend.enabled ? "true" : "false",
    manager.GetQuorumThreshold(),
    manager.GetMinQuorum(),
    manager.GetSupportFloorNewBar(),
    manager.GetSupportFloorIntrabar(),
    m_config.intrabarDynamicQuorumEnabled ? "true" : "false",
    MathMax(0.0, MathMin(1.0, m_config.pipelineMinConfidence)),
    MathMax(0.0, MathMin(1.0, m_config.validatorNewBarMinQuality)),
    MathMax(0.0, MathMin(1.0, m_config.validatorIntrabarMinQuality)),
    MathMax(10, m_config.deadlockAttributionIntervalSec),
    MathMax(0.0, m_config.pipelineIntrabarConfidenceCap));
    Print("[CURATION] Effective strategy set for ", symbol, ": ", BuildEnabledStrategyList(strategyFlags));
    if(syntheticLeanProfile)
    PrintFormat("[SYMBOL-PROFILE] %s uses the configured synthetic lean roster",
    symbol);

    // Timeframe overrides are applied before registration so strategy Init creates matching handles.
    // The timeframe is consumed by strategy Init, so
    // an indicator handle created later would otherwise be keyed to the wrong bar size.
    for(int si = 0; si < m_config.strategyConfigCount; si++)
        manager.SetStrategyTimeframeConfig(si, m_config.strategyTimeframes[si]);

    // These three inputs are read by the strategies' own Init, so they have to land before registration.
    manager.SetStrategyConstructionInputs(m_config.candlestickRequireTrend,
                                          m_config.enableMomentumScalping,
                                          m_config.momentumScalpCooldownSeconds);

    manager.AutoRegisterStrategies(strategyFlags);
    // Array is pre-sized in Initialize(); place the manager at its symbol index. Do NOT append:
    // appending leaves indices 0..11 NULL, so CSignalGenerator sees an all-NULL manager array.
    m_enterpriseManagers[assignIndex] = manager;
    // m_enterpriseManagerSymbols[assignIndex] is already populated by the Initialize() pre-fill.

    // Math engines + drawing manager are deferred to OnTimer (one symbol per tick)
    // so OnInit is not blocked by per-symbol CopyClose/iATR server calls.
    m_deferredInitEnabled = true;

    // The two rows that can name a timeframe are the only ones that ever differ from the chart's;
    // PERIOD_CURRENT in a row means that strategy inherits the base timeframe.
    string momTf  = (m_config.strategyTimeframes[0] == PERIOD_CURRENT ? "inherit" : EnumToString(m_config.strategyTimeframes[0]));
    string candTf = (m_config.strategyTimeframes[4] == PERIOD_CURRENT ? "inherit" : EnumToString(m_config.strategyTimeframes[4]));
    // The registry is populated before manager construction. AutoRegisterStrategies can therefore
    // enforce eligibility immediately; SyncEnabledWithRegistry reports the reconciled live state.
    PrintFormat("[ENTERPRISE] Manager initialized for %s | registered=%d | profile=%s | baseTF=chart(%s) | tfOverride Momentum=%s Candlestick=%s",
                symbol, manager.GetStrategyCount(), symbolProfile,
                EnumToString((ENUM_TIMEFRAMES)Period()), momTf, candTf);
    return true;
}

// Forwarders to strategy flag and symbol classification helpers.

bool BuildStrategyFlags(bool& flags[])
{
    return COrchestratorStrategyFlagBuilder::BuildStrategyFlags(m_config, flags);
}

bool BuildStrategyFlagsForSymbol(const string& symbol, const bool& globalFlags[], bool& symbolFlags[])
{
    return COrchestratorStrategyFlagBuilder::BuildStrategyFlagsForSymbol(
        m_config, GetPointer(m_multiAssetProfiler), symbol, globalFlags, symbolFlags);
}

int CountEffectiveIndicatorStrategiesForSymbol(const bool& symbolFlags[])
{
    return COrchestratorSymbolClassifier::CountEffectiveIndicatorStrategiesForSymbol(symbolFlags);
}

string BuildEnabledStrategyList(const bool& strategyFlags[])
{
    return COrchestratorSymbolClassifier::BuildEnabledStrategyList(strategyFlags);
}

// The operator's InpWeight* for a flag slot, falling back to the catalog row when a row has no slot.
double StrategyConfigWeight(const int siIndex, const double catalogFallback)
{
    switch(siIndex)
    {
        case SI_MOMENTUM:               return m_config.weightMomentum;
        case SI_TREND:                  return m_config.weightTrend;
        case SI_SUPPORT_RESISTANCE:     return m_config.weightSupportResistance;
        case SI_CANDLESTICK:            return m_config.weightCandlestick;
        case SI_MEAN_REVERSION:         return m_config.weightMeanReversion;
        case SI_VOLATILITY_BREAKOUT:    return m_config.weightVolatilityBreakout;
        case SI_STATISTICAL_ARBITRAGE:  return m_config.weightStatisticalArbitrage;
        case SI_FVG_SCALPER:            return m_config.weightFVGScalper;
        case SI_TURTLE_SOUP:            return m_config.weightTurtleSoup;
        case SI_BREAKER_BLOCK:          return m_config.weightBreakerBlock;
        case SI_NY_OPEN_GAP:            return m_config.weightNYOpenGap;
        case SI_ASIAN_RANGE_BREAK:      return m_config.weightAsianRangeBreak;
        case SI_LIQUIDITY_SWEEP:        return m_config.weightLiquiditySweep;
        case SI_RANGE_COMPRESSION:      return m_config.weightRangeCompression;
        case SI_DONCHIAN_BREAKOUT:      return m_config.weightDonchianBreakout;
        case SI_RSI2_PULLBACK:          return m_config.weightRSI2Pullback;
        case SI_DAILY_LEVEL_BREAKOUT:   return m_config.weightDailyLevelBreakout;
        case SI_DAILY_LEVEL_FADE:       return m_config.weightDailyLevelFade;
        case SI_EMA_RIBBON:             return m_config.weightEMARibbon;
        case SI_GAP_CONTINUATION:       return m_config.weightGapContinuation;
        case SI_OPENING_RANGE_BREAKOUT: return m_config.weightOpeningRangeBreakout;
        case SI_ICT_SESSION_GAP:        return m_config.weightICTSessionGap;
        case SI_ICT_STRUCTURE_SHIFT:    return m_config.weightICTStructureShift;
        case SI_VOLATILITY_TREND_PULLBACK: return m_config.weightVolatilityTrendPullback;
    }
    return catalogFallback;
}

// The catalog row is what RegisterStrategy hands the roster, and consensus reads the roster, so an
// InpWeight* has to be written into the row before the first manager registers. Every row that moves
// prints its own [CATALOG] line; a row that keeps the code default means the input was never applied.
void ApplyCatalogWeightOverrides()
{
    BuildStrategyCatalog();
    for(int ci = 0; ci < g_strategyCatalogCount; ci++)
    {
        if(g_strategyCatalog[ci].kind != CAT_KIND_INDICATOR)
            continue;
        const int fi = CatalogEnableSlot(ci);
        CatalogApplyConfigWeight(fi, StrategyConfigWeight(fi, g_strategyCatalog[ci].weight));
    }
}

string GetInstrumentExecutionProfileName(const string& symbol)
{
    return COrchestratorSymbolClassifier::GetInstrumentExecutionProfileName(symbol);
}

string GetSymbolStrategyProfileLabel(const string& symbol, const bool& strategyFlags[])
{
    return COrchestratorSymbolClassifier::GetSymbolStrategyProfileLabel(symbol, strategyFlags);
}

bool UseSyntheticLeanRosterProfile(const string& symbol, const bool& strategyFlags[])
{
    return COrchestratorSymbolClassifier::UseSyntheticLeanRosterProfile(m_config, symbol, strategyFlags);
}

// Intentionally shadows the same-named free function in Core/Utils/Instruments.mqh.
bool IsSyntheticIndexSymbolName(const string& symbol)
{
    return COrchestratorSymbolClassifier::IsSyntheticIndexSymbolName(symbol);
}

double ResolveAIRuntimeVoteThreshold(ENUM_EA_MODE effectiveMode)
{
    return COrchestratorModeResolver::ResolveAIRuntimeVoteThreshold(m_config, effectiveMode);
}

ENUM_EA_MODE ResolveEffectiveEAMode()
{
    return COrchestratorModeResolver::ResolveEffectiveEAMode(m_config, m_registryAggregator.GetStrategyRegistry());
}

bool BuildStrategyRegistry(const bool& strategyFlags[])
{
    CStrategyRegistry* strategyRegistry = m_registryAggregator.GetStrategyRegistry();
    if(strategyRegistry == NULL) return false;

    strategyRegistry.Reset();
    strategyRegistry.SetMode(m_config.eaMode);

    // Only register indicators if not in strict AI_ONLY mode
    if(m_config.eaMode != EA_MODE_AI_ONLY)
    {
        // Definitions come from the catalog, so a strategy cannot be enabled by input and then silently
        // fail the registry filter because nobody added a hand-written row for it.
        BuildStrategyCatalog();
        for(int ci = 0; ci < g_strategyCatalogCount; ci++)
        {
            if(g_strategyCatalog[ci].kind != CAT_KIND_INDICATOR)
                continue;

            if(g_strategyCatalog[ci].registryType < 0)
            {
                PrintFormat("[STRATEGY-REGISTRY] %s has no registryType in its catalog row - it cannot pass the registry filter",
                            g_strategyCatalog[ci].name);
                continue;
            }

            const int fi = CatalogEnableSlot(ci);
            bool enabled = (fi < 0) || (ArraySize(strategyFlags) > fi && strategyFlags[fi]);
            if(!enabled)
                continue;

            strategyRegistry.RegisterDefinition(g_strategyCatalog[ci].name,
                                                (ENUM_STRATEGY_TYPE)g_strategyCatalog[ci].registryType,
                                                false, true, false,
                                                g_strategyCatalog[ci].weight);
        }
    }

    bool aiBaseEnabled = m_config.enableAIMode;
    double aiWeight = MathMax(0.1, m_config.aiWeightMultiplier);
    strategyRegistry.RegisterDefinition("Neural Network AI", STRATEGY_BRAIN, true,
    (aiBaseEnabled && m_config.enableNeuralNetwork), false, aiWeight);
    strategyRegistry.RegisterDefinition("Transformer AI", STRATEGY_AI_ENHANCED, true,
    (aiBaseEnabled && m_config.enableTransformer), false, aiWeight);
    strategyRegistry.RegisterDefinition("Ensemble AI", STRATEGY_AI_ENHANCED, true,
    (aiBaseEnabled && m_config.enableEnsemble), false, aiWeight);
    strategyRegistry.RegisterDefinition("ONNX AI", STRATEGY_AI_ENHANCED, true,
    (aiBaseEnabled && m_config.enableOnnxAI), false, 2.00);
    strategyRegistry.RegisterDefinition("Python Bridge AI", STRATEGY_AI_ENHANCED, true,
    (aiBaseEnabled && m_config.enablePythonBridgeAI), false, 1.50);

    PrintFormat("[STRATEGY-REGISTRY] %s", strategyRegistry.BuildStatusReport());
    return true;
}

void ReconcileStrategyRegistry()
{
    CStrategyRegistry* strategyRegistry = m_registryAggregator.GetStrategyRegistry();
    if(strategyRegistry == NULL)
        return;

    for(int descriptorIndex = 0; descriptorIndex < strategyRegistry.GetDescriptorCount(); descriptorIndex++)
    {
        SStrategyDescriptor descriptor;
        if(!strategyRegistry.GetDescriptor(descriptorIndex, descriptor))
            continue;

        bool registered = false;
        bool healthy = false;
        for(int managerIndex = 0; managerIndex < ArraySize(m_enterpriseManagers); managerIndex++)
        {
            CEnterpriseStrategyManager* manager = m_enterpriseManagers[managerIndex];
            if(manager == NULL)
                continue;
            for(int strategyIndex = 0; strategyIndex < manager.GetStrategyCount(); strategyIndex++)
            {
                if(manager.GetStrategyName(strategyIndex) != descriptor.name)
                    continue;
                registered = true;
                IStrategy* strategy = manager.GetStrategyPtr(strategyIndex);
                if(strategy != NULL && strategy.IsStrategyHealthy())
                    healthy = true;
            }
        }

        strategyRegistry.MarkRegistered(descriptor.name, registered, descriptor.failReason);
        strategyRegistry.MarkInitialized(descriptor.name, registered);
        strategyRegistry.MarkHealthy(descriptor.name, healthy);
    }
}

bool HasHealthyAILiveVoter()
{
    CStrategyRegistry* strategyRegistry = m_registryAggregator.GetStrategyRegistry();
    if(strategyRegistry == NULL)
        return false;

    for(int managerIndex = 0; managerIndex < ArraySize(m_enterpriseManagers); managerIndex++)
    {
        CEnterpriseStrategyManager* manager = m_enterpriseManagers[managerIndex];
        if(manager == NULL)
            continue;
        for(int strategyIndex = 0; strategyIndex < manager.GetStrategyCount(); strategyIndex++)
        {
            if(!manager.IsStrategyEnabled(strategyIndex) ||
               !manager.IsStrategyLiveVotingEnabled(strategyIndex))
                continue;

            SStrategyDescriptor descriptor;
            if(!strategyRegistry.GetDescriptorByName(manager.GetStrategyName(strategyIndex), descriptor) ||
               !descriptor.isAI || !strategyRegistry.IsStrategyEligible(descriptor.name))
                continue;

            IStrategy* strategy = manager.GetStrategyPtr(strategyIndex);
            if(strategy != NULL && strategy.IsEnabled() && strategy.ValidateParameters() &&
               strategy.IsStrategyHealthy())
                return true;
        }
    }
    return false;
}

void LogAIRuntimeTopology()
{
    // __FILE__ is passed here so [RUNTIME-FINGERPRINT] keeps printing this file's name.
    COrchestratorModeResolver::LogAIRuntimeTopology(m_config,
                                                    m_registryAggregator.GetStrategyRegistry(),
                                                    __FILE__,
                                                    m_enterpriseManagerSymbols[0]);
    m_aiTopologyLogged = true;
}

void LogPositionLifecycleConfig()
{
    COrchestratorModeResolver::LogPositionLifecycleConfig(m_config);
}

void ReleaseNeuralNetStrategies()
{
    // Do NOT delete the neural nets: they are owned by the adapters, which the strategy
    // managers own. Clear the pointers only.
    for(int i = 0; i < ArraySize(m_neuralNetStrategies); i++)
    {
        m_neuralNetStrategies[i] = NULL;
    }
    ArrayResize(m_neuralNetStrategies, 0);
    ArrayResize(m_neuralNetStrategySymbols, 0);
    m_attributionManager.ClearAll();
}

    // Catalog-driven AI adapter registration: one loop over the CAT_KIND_AI rows of StrategyCatalog.mqh.

    bool IsCatalogAIRowEnabled(const ENUM_CATALOG_AI k)
    {
        switch(k)
        {
            case CAT_AI_NEURAL_NET:    return m_config.enableNeuralNetwork;
            case CAT_AI_TRANSFORMER:   return m_config.enableTransformer;
            case CAT_AI_ENSEMBLE:      return m_config.enableEnsemble;
            case CAT_AI_ONNX:          return m_config.enableOnnxAI;
            case CAT_AI_PYTHON_BRIDGE: return m_config.enablePythonBridgeAI;
            default:                   return false;
        }
    }

    // Gates that run BEFORE the factory call. Returning false skips the row;
    // alreadyLive=true means this symbol already holds the adapter.
    bool CatalogAIPreCreateGate(const ENUM_CATALOG_AI k, const string symbol, bool &alreadyLive)
    {
        alreadyLive = false;

        switch(k)
        {
            case CAT_AI_NEURAL_NET:
            {
                for(int i = 0; i < ArraySize(m_neuralNetStrategies); i++)
                {
                    if(m_neuralNetStrategySymbols[i] == symbol && m_neuralNetStrategies[i] != NULL)
                    {
                        alreadyLive = true;
                        return false;
                    }
                }
                return true;
            }

            case CAT_AI_ONNX:
                // Backoff/disable state and the retry log line live in CONNXInitManager;
                // still in backoff => skip this attempt.
                return m_onnxInit.ShouldAttemptInit(symbol);

            case CAT_AI_PYTHON_BRIDGE:
                // Python Bridge AI keeps its OWN predicate (IsInitialized), which is
                // deliberately different from the Statistical Arbitrage bridge gate.
                if(m_pythonBridge == NULL || !m_pythonBridge.IsInitialized())
                {
                    Print("[AI-MODE] Python Bridge not initialized; skipping Python Bridge AI for ", symbol);
                    return false;
                }
                return true;

            default:
                return true;
        }
    }

    // Prepares the adapter after the factory call, before registration. The caller owns
    // `adapter` until this returns true.
    bool PrepareCatalogAIAdapter(const ENUM_CATALOG_AI k, IStrategy* adapter,
                                 const string symbol, ENUM_TIMEFRAMES tf)
    {
        if(adapter == NULL)
            return false;

        switch(k)
        {
            case CAT_AI_NEURAL_NET:
            {
                CAIStrategyAdapter* nnAdapter = (CAIStrategyAdapter*)adapter;

                CNeuralNetworkStrategy* nn = nnAdapter.GetNeuralNetwork();
                if(nn == NULL)
                {
                    Print("[AI-MODE] Adapter has no neural network for ", symbol);
                    return false;
                }

                nn.SetOnlineTrainingEnabled(m_config.enableNNOnlineTraining);
                nn.SetWeightMutationEnabled(m_config.enableNNWeightMutation);
                nn.SetConfidenceThreshold(ResolveAIRuntimeVoteThreshold(m_config.eaMode));

                if(!nn.Initialize(symbol, tf))
                {
                    Print("[AI-MODE] Neural Network initialization failed for ", symbol);
                    return false;
                }

                nn.ConfigureOnlineLearning(m_config.enableNNOnlineTraining && m_config.enableNNPseudoLabeling,
                                           m_config.nnPseudoLabelBarsAhead,
                                           m_config.nnSampleIntervalSeconds,
                                           m_config.nnCheckpointEveryLabeled);

                // Store reference for backward compatibility (dashboard, etc.)
                int currentSize = ArraySize(m_neuralNetStrategies);
                ArrayResize(m_neuralNetStrategies, currentSize + 1);
                ArrayResize(m_neuralNetStrategySymbols, currentSize + 1);
                m_neuralNetStrategies[currentSize] = nn;  // Non-owning reference
                m_neuralNetStrategySymbols[currentSize] = symbol;
                return true;
            }

            case CAT_AI_TRANSFORMER:
            {
                CTransformerAIStrategyAdapter* tAdapter = (CTransformerAIStrategyAdapter*)adapter;
                if(!tAdapter.InitializeAI(symbol, tf, NULL))
                {
                    Print("[AI-MODE] Transformer AI adapter initialization failed for ", symbol);
                    return false;
                }
                return true;
            }

            case CAT_AI_ENSEMBLE:
            {
                CEnsembleAIStrategyAdapter* eAdapter = (CEnsembleAIStrategyAdapter*)adapter;
                if(!eAdapter.InitializeAI(symbol, tf, NULL))
                {
                    Print("[AI-MODE] Ensemble AI adapter initialization failed for ", symbol);
                    return false;
                }
                return true;
            }

            case CAT_AI_ONNX:
            {
                COnnxAIStrategyAdapter* oAdapter = (COnnxAIStrategyAdapter*)adapter;
                if(!oAdapter.InitializeAI(symbol, tf, NULL))
                {
                    Print("[AI-MODE] ONNX AI adapter initialization failed for ", symbol);
                    HandleONNXInitFailure(symbol);
                    return false;
                }
                return true;
            }

            case CAT_AI_PYTHON_BRIDGE:
            {
                CPythonBridgeAIStrategyAdapter* pAdapter = (CPythonBridgeAIStrategyAdapter*)adapter;
                pAdapter.SetPythonBridge(m_pythonBridge);
                return true;
            }

            default:
                return false;
        }
    }

    // Shared registration tail: weight resolution, RegisterStrategy, bookkeeping, ONNX hooks.
    bool RegisterCatalogAIAdapter(CEnterpriseStrategyManager* mgr, const int catIdx,
                                  IStrategy* adapter, const string symbol)
    {
        if(mgr == NULL || adapter == NULL)
            return false;
        if(catIdx < 0 || catIdx >= g_strategyCatalogCount)
            return false;

        const string          name = g_strategyCatalog[catIdx].name;
        const ENUM_CATALOG_AI k    = g_strategyCatalog[catIdx].aiKind;

        // Register adapter with symbol manager (manager takes ownership)
        CStrategyRegistry* stratRegLocal = m_registryAggregator.GetStrategyRegistry();
        double aiWeight = -1.0;
        if(stratRegLocal != NULL)
            aiWeight = stratRegLocal.GetWeightByName(name);
        if(aiWeight <= 0.0)
            aiWeight = (g_strategyCatalog[catIdx].aiFallbackWeight > 0.0)
                       ? g_strategyCatalog[catIdx].aiFallbackWeight
                       : MathMax(0.1, m_config.aiWeightMultiplier);

        if(!mgr.RegisterStrategy(adapter, name, true, aiWeight,
                                 g_strategyCatalog[catIdx].tier,
                                 g_strategyCatalog[catIdx].timeframe,
                                 g_strategyCatalog[catIdx].role,
                                 g_strategyCatalog[catIdx].cluster,
                                 g_strategyCatalog[catIdx].liveVoting))
        {
            Print("[AI-MODE] WARNING: Failed to register ", name, " adapter for ", symbol);
            if(stratRegLocal != NULL)
                stratRegLocal.MarkRegistered(name, false, g_strategyCatalog[catIdx].failReason);
            // RegisterStrategy() already deleted the adapter on failure; do not delete it again.
            if(k == CAT_AI_ONNX)
                HandleONNXInitFailure(symbol);
            return false;
        }

        if(k == CAT_AI_ONNX)
            m_onnxInit.RegisterSuccess();

        Print("[AI-MODE] ", name, " ready for ", symbol);
        return true;
    }

    // Registers every enabled AI catalog row for one symbol; returns how many are live.
    int RegisterCatalogAIStrategiesForSymbol(const string symbol, ENUM_TIMEFRAMES timeframe)
    {
        BuildStrategyCatalog();

        CEnterpriseStrategyManager* symbolManager = GetEnterpriseManagerForSymbol(symbol);
        CStrategyRegistry* strategyRegistry = m_registryAggregator.GetStrategyRegistry();
        if(symbolManager == NULL)
        {
            Print("[AI-MODE] Skipping AI adapter initialization; no strategy manager for ", symbol);
            return 0;
        }

        int okCount = 0;
        for(int i = 0; i < g_strategyCatalogCount; i++)
        {
            if(g_strategyCatalog[i].kind != CAT_KIND_AI)
                continue;
            if(strategyRegistry != NULL && !strategyRegistry.IsStrategyEligible(g_strategyCatalog[i].name))
                continue;

            const ENUM_CATALOG_AI k = g_strategyCatalog[i].aiKind;
            if(!IsCatalogAIRowEnabled(k))
                continue;
            if(!CatalogSymbolAllowed(i, symbol))
                continue;

            bool alreadyLive = false;
            if(!CatalogAIPreCreateGate(k, symbol, alreadyLive))
            {
                if(alreadyLive)
                    okCount++;
                continue;
            }

            // The adapter owns its model; created through the strategy factory, then configured by
            // PrepareCatalogAIAdapter with this symbol's timeframe.
            IStrategy* adapter = CStrategyFactory::Create(g_strategyCatalog[i].factoryName);
            if(adapter == NULL)
            {
                Print("[AI-MODE] Failed to create ", g_strategyCatalog[i].name, " adapter for ", symbol);
                if(k == CAT_AI_ONNX)
                    HandleONNXInitFailure(symbol);
                continue;
            }

            if(!PrepareCatalogAIAdapter(k, adapter, symbol, timeframe))
            {
                // Not yet owned by any manager - the orchestrator must free it.
                delete adapter;
                continue;
            }

            if(RegisterCatalogAIAdapter(symbolManager, i, adapter, symbol))
                okCount++;
        }

        return okCount;
    }

    // ONNX failure entry point; attempt counting, the 3-failure disable threshold and logging live in CONNXInitManager.
        void HandleONNXInitFailure(const string symbol)
        {
            m_onnxInit.RegisterFailure(symbol);
            }

        public:
        CEnterpriseStrategyManager* GetEnterpriseManagerForSymbol(const string symbol)
{
    int idx = FindEnterpriseManagerIndex(symbol);
    if(idx < 0 || idx >= ArraySize(m_enterpriseManagers))
    return NULL;
    return m_enterpriseManagers[idx];
}

int FindEnterpriseManagerIndex(const string symbol)
{
    for(int i = 0; i < ArraySize(m_enterpriseManagerSymbols); i++)
    {
        if(m_enterpriseManagerSymbols[i] == symbol)
        return i;
    }
    return -1;
}

// The engine arrays are owned by COrchestratorMathEngineHub; the manager array and symbol
// list are still owned here and are passed through.
void ApplyHurstWeightModifiersToRegime()
{
    m_mathEngineHub.ApplyHurstWeightModifiersToRegime(m_config, m_enterpriseManagers, m_enterpriseManagerSymbols);
}

void ReleaseEnterpriseManagers()
{
    for(int i = 0; i < ArraySize(m_enterpriseManagers); i++)
    {
        if(m_enterpriseManagers[i] != NULL)
        {
            m_enterpriseManagers[i].Deinit();
            delete m_enterpriseManagers[i];
            m_enterpriseManagers[i] = NULL;
        }
    }
    ArrayResize(m_enterpriseManagers, 0);
    ArrayResize(m_enterpriseManagerSymbols, 0);
    ArrayResize(m_spikeTickCursors, 0);
}

void OnTick()
{
    // Emergency close request from the circuit breaker
    if(m_unifiedRiskManager.IsEmergencyCloseRequested())
    {
        PrintFormat("[RISK-EMERGENCY] Emergency close requested - closing all positions");
        m_tradeManager.CloseAllPositions("", "Emergency close", m_config.emergencyFlattenAllAccountPositions);
        m_unifiedRiskManager.ResetEmergencyCloseRequested();
    }

    // Basket equity stop close-on-breach sweep (magic-filtered; manual positions safe)
    if(m_basketEquityStop.ShouldCloseBasket())
        m_basketEquityStop.CloseBasket();

    ProcessTickSafetyLoop();

    // VPIN/OFI tick feed, throttled to 200 ms inside the hub. The loop bound stays
    // ArraySize(m_mathEngineSymbols), which the hub exposes as GetSymbolCount().
    m_mathEngineHub.FeedMicrostructure(m_mathEngineHub.GetSymbolCount());

    // Feed tick data to Skew Step Analyzer (throttled to 500 ms)
    if(m_config.enableSkewStepAnalyzer && m_skewStepAnalyzer.IsInitialized())
    {
        static uint s_lastSkewStepFeed = 0;
        uint nowMs = EAClockMs();
        if(nowMs - s_lastSkewStepFeed >= 500)
        {
            CDerivAssetProfiler* derivProf = m_multiAssetProfiler.GetDerivProfiler();
            if(derivProf != NULL)
            {
                for(int i = 0; i < ArraySize(m_enterpriseManagerSymbols); i++)
                {
                    string sym = m_enterpriseManagerSymbols[i];
                    ENUM_DERIV_FAMILY family = derivProf.DetectFamily(sym);
                    if(family == DERIV_SKEW_STEP)
                    {
                        double close0 = iClose(sym, PERIOD_M1, 0);
                        double close1 = iClose(sym, PERIOD_M1, 1);
                        if(close0 > 0 && close1 > 0)
                        {
                            double stepSize = close0 - close1;
                            m_skewStepAnalyzer.RecordStep(stepSize);
                        }
                    }
                }
            }
            s_lastSkewStepFeed = nowMs;
        }
    }

    // Fast-path scalp evaluation on ticks (dual-path architecture), throttled to 1 s:
    // ShouldEnterScalp does indicator/ATR/cost/risk work for every symbol in the universe.
    static uint s_lastScalpFastPathMs = 0;
    uint scalpNowMs = EAClockMs();
    if(m_config.enableScalpEngine && m_scalpEngine.IsInitialized()
       && scalpNowMs - s_lastScalpFastPathMs >= 1000)
    {
        s_lastScalpFastPathMs = scalpNowMs;
        ProcessScalpFastPath();
    }
}

string BuildDashboardStrategiesJson()
{
    string json = "\"strategies\":[";
    int added = 0;
    for(int managerIndex = 0; managerIndex < m_managerCount; managerIndex++)
    {
        CEnterpriseStrategyManager* manager = m_enterpriseManagers[managerIndex];
        if(manager == NULL)
            continue;
        string symbol = manager.GetManagedSymbol();
        for(int strategyIndex = 0; strategyIndex < manager.GetStrategyCount(); strategyIndex++)
        {
            bool enabled = manager.IsStrategyEnabled(strategyIndex);
            bool voting = manager.IsStrategyLiveVotingEnabled(strategyIndex);
            string mode = !enabled ? "OFF" : (voting ? "ACTIVE" : "SHADOW");
            if(added > 0) json += ",";
            string strategyName = manager.GetStrategyName(strategyIndex);
            json += "{";
            json += "\"name\":\"" + CDashBridgeJson::EscapeJsonString(strategyName) + "\",";
            json += "\"symbol\":\"" + CDashBridgeJson::EscapeJsonString(symbol) + "\",";
            json += "\"role\":\"" + StrategyRoleToString((ENUM_STRATEGY_ROLE)manager.GetStrategyRole(strategyIndex)) + "\",";
            json += "\"mode\":\"" + mode + "\",";
            json += "\"weight\":" + DoubleToString(manager.GetStrategyWeight(strategyIndex), 4);
            json += "}";
            added++;
        }
    }
    return json + "]";
}

string BuildDashboardConsensusJson()
{
    string json = "\"consensus\":{\"symbols\":{";
    int added = 0;
    for(int managerIndex = 0; managerIndex < m_managerCount; managerIndex++)
    {
        CEnterpriseStrategyManager* manager = m_enterpriseManagers[managerIndex];
        if(manager == NULL)
            continue;
        SConsensusDecisionContext context;
        manager.GetLastDecisionContextValue(context);
        if(context.signal == TRADE_SIGNAL_NONE || context.symbol == "")
            continue;
        string symbol = manager.GetManagedSymbol();
        int activeVoters = 0;
        for(int strategyIndex = 0; strategyIndex < manager.GetStrategyCount(); strategyIndex++)
        {
            if(manager.IsStrategyEnabled(strategyIndex) && manager.IsStrategyLiveVotingEnabled(strategyIndex))
                activeVoters++;
        }
        if(added > 0) json += ",";
        json += "\"" + CDashBridgeJson::EscapeJsonString(symbol) + "\":{";
        json += "\"last_signal\":\"" + TradeSignalToString(context.signal) + "\",";
        json += "\"confidence\":" + DoubleToString(context.confidence, 4) + ",";
        json += "\"buy_score\":" + DoubleToString(context.buyScore, 4) + ",";
        json += "\"sell_score\":" + DoubleToString(context.sellScore, 4) + ",";
        json += "\"quorum_met\":true,";
        json += "\"veto_code\":\"" + CDashBridgeJson::EscapeJsonString(context.vetoCode) + "\",";
        json += "\"active_strategies\":" + IntegerToString(activeVoters) + ",";
        json += "\"voted_strategies\":" + IntegerToString(context.confluence) + ",";
        json += "\"dominant_cluster\":\"" + StrategyClusterToString(context.dominantCluster) + "\"";
        json += "}";
        added++;
    }
    return json + "}}";
}

string BuildDashboardScalpJson()
{
    bool available = m_scalpEngine.IsInitialized();
    if(!available)
        return "\"scalp\":{\"available\":false}";
    SScalpConfig config = m_scalpEngine.GetConfig();
    string json = "\"scalp\":{\"available\":true,";
    json += "\"active\":true,";
    json += "\"open_positions\":" + IntegerToString(m_scalpEngine.CountScalpPositions()) + ",";
    json += "\"max_positions\":" + IntegerToString(config.maxScalpPositions) + ",";
    json += "\"pending_async\":" + IntegerToString(m_scalpEngine.GetPendingAsyncCount());
    return json + "}";
}

void PublishDashboardSnapshot()
{
    if(m_dashboardBridge == NULL)
        return;

    m_dashboardBridge.SetHeartbeatCounters(
        m_heartbeat.GetScansAttempted(), m_heartbeat.GetSignalsGenerated(),
        m_heartbeat.GetSignalsValidated(), (ulong)m_tradeManager.GetFilledOrders(),
        m_heartbeat.GetSyntheticSpikeEvents());

    SUnifiedRiskSnapshot riskSnapshot = m_unifiedRiskManager.GetSnapshot();
    m_dashboardBridge.SetRiskData(
        riskSnapshot.activeRiskPerTradePercent, riskSnapshot.dailyRiskUsedPercent,
        riskSnapshot.dailyEntryRiskUsedPercent, riskSnapshot.dailyMarkToMarketLossPercent,
        riskSnapshot.openExposureRiskPercent, riskSnapshot.maxDailyRiskPercent,
        riskSnapshot.portfolioRiskPercent, riskSnapshot.currentDrawdownPercent,
        riskSnapshot.conservativeMode, riskSnapshot.emergencyMode,
        riskSnapshot.gateApprovedCount, riskSnapshot.gateRejectedCount);

    SPerformanceMetrics metrics = m_performanceAnalytics.GetPerformanceMetrics();
    m_dashboardBridge.SetPerformanceData(
        metrics.totalTrades, metrics.winRate / 100.0, metrics.profitFactor,
        metrics.sharpeRatio, metrics.maxDrawdown, metrics.recoveryFactor,
        metrics.totalProfit, metrics.averageWin, metrics.averageLoss);

    if(m_pythonBridge != NULL)
    {
        SPythonBridgeHealthStatus bridgeStatus = m_pythonBridge.GetHealthStatus();
        m_dashboardBridge.SetPythonBridgeData(
            bridgeStatus.connected, bridgeStatus.version.version,
            bridgeStatus.request_count, bridgeStatus.success_count, bridgeStatus.error_count);
    }

    if(ArraySize(m_neuralNetStrategies) > 0 && m_neuralNetStrategies[0] != NULL &&
       m_neuralNetStrategies[0].IsInferenceInitialized())
    {
        CNeuralNetworkStrategy* neural = m_neuralNetStrategies[0];
        ENUM_TRADE_SIGNAL neuralSignal = TRADE_SIGNAL_NONE;
        double neuralConfidence = 0.0;
        neural.GetCachedNeuralSignal(neuralSignal, neuralConfidence);
        double regimeProbs[];
        neural.GetRegimeProbs(regimeProbs);
        double trendProb = (ArraySize(regimeProbs) > 0 && MathIsValidNumber(regimeProbs[0])) ? regimeProbs[0] : -1.0;
        double rangeProb = (ArraySize(regimeProbs) > 1 && MathIsValidNumber(regimeProbs[1])) ? regimeProbs[1] : -1.0;
        double volatileProb = (ArraySize(regimeProbs) > 2 && MathIsValidNumber(regimeProbs[2])) ? regimeProbs[2] : -1.0;
        double spikeProb = (ArraySize(regimeProbs) > 3 && MathIsValidNumber(regimeProbs[3])) ? regimeProbs[3] : -1.0;
        int metaFeatures = 0, metaCooldown = 0, metaEarlyStop = 0, metaSamples = 0, metaOutcomes = 0;
        double metaWinRate = -1.0, metaAvgConfidence = -1.0;
        neural.GetMetaLabelerTelemetry(metaFeatures, metaCooldown, metaEarlyStop,
                                       metaWinRate, metaAvgConfidence, metaSamples, metaOutcomes);
        if(metaOutcomes == 0)
        {
            metaWinRate = -1.0;
            metaAvgConfidence = -1.0;
        }
        string regimeName = "UNKNOWN";
        int regimeIndex = neural.GetCurrentRegime();
        if(regimeIndex == 0) regimeName = "TREND";
        else if(regimeIndex == 1) regimeName = "RANGE";
        else if(regimeIndex == 2) regimeName = "VOLAT";
        else if(regimeIndex == 3) regimeName = "SPIKE";
        string neuralSignalText = TradeSignalToString(neuralSignal);
        m_dashboardBridge.SetAIData(
            true, neuralSignalText, neuralConfidence,
            neural.GetCompletedTradesCount(), neural.GetTrainingSteps(),
            neural.GetLastUncertainty(), neural.GetConformalAlpha(),
            neural.GetAssetClass(), neural.GetBarrierK(), neural.GetBarrierVertBars(),
            neural.GetTradeLinkedLabels(), neural.GetNormalizationReady(),
            regimeName, trendProb, rangeProb, volatileProb, spikeProb,
            metaFeatures, metaCooldown, metaEarlyStop, metaWinRate, metaAvgConfidence, metaSamples);
    }
    else
        m_dashboardBridge.ClearAIData();

    string executionMode = EAModeToString(ResolveEffectiveEAMode());
    string strategiesJson = BuildDashboardStrategiesJson();
    string consensusJson = BuildDashboardConsensusJson();
    string scalpJson = BuildDashboardScalpJson();
    m_dashboardBridge.SetRuntimeData(executionMode, strategiesJson, consensusJson, scalpJson);
}

// Engine-injection states for the one-line-per-symbol [WIRE-STATUS] report below.
static string WireStateName(const int st)
{
    if(st == 0) return "wired";
    if(st == 1) return "NO-ENGINE";
    if(st == 2) return "not-registered";
    return "CAST-FAILED";
}

void OnTimer()
{
    // Early exit during shutdown: released resources must not be touched.
    if(m_shuttingDown)
    return;

    // Deferred per-symbol initialization: math engines + drawing managers are created
    // one symbol per timer tick so OnInit returns immediately instead of blocking for
    // tens of seconds per symbol on blocking CopyClose/iATR history requests. Engine
    // injection into each symbol's strategies happens here, once that symbol's engines
    // exist (moved out of InitializeEnterpriseManagers() for this reason).
    if(m_deferredInitEnabled)
    {
        uint nowMs = EAClockMs();
        if(m_deferredInitLastTime == 0 || nowMs - m_deferredInitLastTime >= DEFERRED_INIT_INTERVAL_MS)
        {
            // Symbols skipped in InitializeEnterpriseManagers() (no eligible strategies)
            // keep a NULL manager: nothing to create or wire for them.
            while(m_deferredInitNextSymbol < m_managerCount &&
                  m_enterpriseManagers[m_deferredInitNextSymbol] == NULL)
                m_deferredInitNextSymbol++;

            if(m_deferredInitNextSymbol < m_managerCount)
            {
                int    symIdx   = m_deferredInitNextSymbol;
                string sym      = m_enterpriseManagerSymbols[symIdx];

                if(sym != "")
                {
                    // Blocking per-symbol engine creation (history loads): one symbol per tick.
                    m_mathEngineHub.CreateEnginesForSymbol(m_config, sym);

                    if(m_config.enableVisualAnalysis)
                    {
                        CChartDrawingManager* draw = new CChartDrawingManager();
                        if(draw != NULL)
                        {
                            if(draw.Initialize(sym, (ENUM_TIMEFRAMES)Period(), "VIS_"))
                            {
                                SDrawingConfig drawConfig;
                                drawConfig.enableDrawing = true;
                                drawConfig.maxObjectAge = m_config.maxVisualObjects;
                                draw.SetConfiguration(drawConfig);
                                draw.SetMaxObjects(MathMin(450, m_config.maxVisualObjects));

                                int dSize = ArraySize(m_drawingManagers);
                                ArrayResize(m_drawingManagers, dSize + 1);
                                ArrayResize(m_drawingManagerSymbols, dSize + 1);
                                m_drawingManagers[dSize] = draw;
                                m_drawingManagerSymbols[dSize] = sym;

                                CEnterpriseStrategyManager* manager = m_enterpriseManagers[symIdx];
                                if(manager != NULL)
                                    manager.SetDrawingManager(draw);
                                Print("[VISUAL] Drawing manager initialized for ", sym);
                            }
                            else
                                delete draw;
                        }
                    }

                    // Inject this symbol's engines into its strategies. The engines only exist now
                    // that CreateEnginesForSymbol ran for this symbol, so this wiring belongs here.
                    int mathIdx = m_mathEngineHub.FindSymbolIndex(sym);
                    if(mathIdx >= 0)
                    {
                        CHurstEngine* hurst = m_mathEngineHub.GetHurstEngine(mathIdx);
                        COrnsteinUhlenbeckEngine* ou = m_mathEngineHub.GetOUEngine(mathIdx);
                        CVPINFilter* vpin = m_mathEngineHub.GetVPINFilter(mathIdx);
                        COrderFlowImbalanceEngine* ofi = m_mathEngineHub.GetOFIEngine(mathIdx);

                        // Wire EnterpriseStrategyManager-level engines (consensus gating)
                        m_enterpriseManagers[symIdx].SetVPINFilter(vpin);
                        // The toxicity shrink reads the hub's filter by symbol: this is the only way a VPIN
                        // measurement reaches a lot, because a filter the modifier created itself never gets fed.
                        m_positionSizer.RegisterVPINFilter(sym, vpin);
                        m_enterpriseManagers[symIdx].SetOFIEngine(ofi);

                        int trendWire = 2;
                        IStrategy* trendStrat = m_enterpriseManagers[symIdx].GetStrategyByName("Trend");
                        if(trendStrat != NULL)
                        {
                            CStrategyTrend* trendPtr = dynamic_cast<CStrategyTrend*>(trendStrat);
                            if(trendPtr == NULL)
                                trendWire = 3;
                            else
                            {
                                trendPtr.SetHurstEngine(hurst);
                                trendPtr.SetVPINFilter(vpin);
                                trendWire = (hurst != NULL) ? 0 : 1;
                            }
                        }

                        int srWire = 2;
                        IStrategy* srStrat = m_enterpriseManagers[symIdx].GetStrategyByName("Support/Resistance");
                        if(srStrat != NULL)
                        {
                            CStrategySupportResistance* srPtr = dynamic_cast<CStrategySupportResistance*>(srStrat);
                            if(srPtr == NULL)
                                srWire = 3;
                            else
                            {
                                srPtr.SetHurstEngine(hurst);
                                srPtr.SetVPINFilter(vpin);
                                srWire = (hurst != NULL) ? 0 : 1;
                            }
                        }

                        // Mean Reversion: Hurst engine (regime lockout)
                        int mrWire = 2;
                        IStrategy* mrStrat = m_enterpriseManagers[symIdx].GetStrategyByName("Mean Reversion");
                        if(mrStrat != NULL)
                        {
                            CMeanReversionStrategy* mrPtr = dynamic_cast<CMeanReversionStrategy*>(mrStrat);
                            if(mrPtr == NULL)
                                mrWire = 3;
                            else
                            {
                                mrPtr.SetHurstEngine(hurst);
                                mrWire = (hurst != NULL) ? 0 : 1;
                            }
                        }

                        // Statistical Arbitrage: OU engine (half-life filter)
                        int saWire = 2;
                        IStrategy* saStrat = m_enterpriseManagers[symIdx].GetStrategyByName("Statistical Arbitrage");
                        if(saStrat != NULL)
                        {
                            CStatisticalArbitrageStrategy* saPtr = dynamic_cast<CStatisticalArbitrageStrategy*>(saStrat);
                            if(saPtr == NULL)
                                saWire = 3;
                            else
                            {
                                saPtr.SetOUEngine(ou);
                                // The catalog registration path never injects the bridge, so without this
                                // the gate stayed NULL and every signal failed as STATARB_PYTHON_BRIDGE_UNAVAILABLE.
                                CPythonBridge* saBridge = ((g_pythonBridge != NULL && g_pythonBridge.IsConnected())
                                                           ? g_pythonBridge : m_pythonBridge);
                                if(saBridge != NULL)
                                    saPtr.SetPythonBridge(saBridge);
                                saWire = (ou != NULL) ? 0 : 1;
                            }
                        }

                        PrintFormat("[WIRE-STATUS] %s | Trend=%s S/R=%s MeanRev=%s StatArb=%s | hurst=%s ou=%s vpin=%s ofi=%s",
                                    sym, WireStateName(trendWire), WireStateName(srWire), WireStateName(mrWire),
                                    WireStateName(saWire),
                                    hurst != NULL ? "on" : "OFF", ou != NULL ? "on" : "OFF",
                                    vpin  != NULL ? "on" : "OFF", ofi != NULL ? "on" : "OFF");

                        if(trendWire == 3 || srWire == 3 || mrWire == 3 || saWire == 3)
                            PrintFormat("[WIRE-CAST-FAIL] %s | a registered strategy is not the class its catalog row names, so its engine was not injected", sym);
                    }
                }

                m_deferredInitNextSymbol++;
                m_deferredInitLastTime = nowMs;
            }
            else
            {
                // Every symbol initialized: register engines with the math registry and the drawing
                // managers with the drawing registry, then switch deferred init off.
                m_mathEngineHub.RegisterMathEngines(m_registryAggregator.GetMathRegistry());

                CDrawingManagerRegistry* drawReg = m_registryAggregator.GetDrawingRegistry();
                if(drawReg != NULL)
                    drawReg.RegisterAll(m_drawingManagers, m_drawingManagerSymbols,
                                        ArraySize(m_drawingManagers));

                m_deferredInitEnabled = false;
                Print("[DEFERRED-INIT] Deferred per-symbol initialization complete for ",
                      IntegerToString(m_deferredInitNextSymbol), " symbols");
            }
        }
    }

    m_mathEngineHub.FeedMicrostructure(m_mathEngineHub.GetSymbolCount());

    // Timer-dependent strategies opt in explicitly; ordinary strategies remain tick/bar driven.
    for(int managerIndex = 0; managerIndex < m_managerCount; managerIndex++)
    {
        CEnterpriseStrategyManager* manager = m_enterpriseManagers[managerIndex];
        if(manager == NULL)
            continue;

        for(int strategyIndex = 0; strategyIndex < manager.GetStrategyCount(); strategyIndex++)
        {
            if(!manager.IsStrategyEnabled(strategyIndex))
                continue;

            IStrategy* strategy = manager.GetStrategyPtr(strategyIndex);
            if(strategy != NULL && strategy.RequiresTimerCallback())
                strategy.OnTimer();
        }
    }

    // Emergency close request from the circuit breaker
    if(m_unifiedRiskManager.IsEmergencyCloseRequested())
    {
        PrintFormat("[RISK-EMERGENCY] Emergency close requested - closing all positions");
        m_tradeManager.CloseAllPositions("", "Emergency close", m_config.emergencyFlattenAllAccountPositions);
        m_unifiedRiskManager.ResetEmergencyCloseRequested();
    }

    // Basket equity stop close-on-breach sweep (magic-filtered; manual positions safe)
    if(m_basketEquityStop.ShouldCloseBasket())
        m_basketEquityStop.CloseBasket();

    bool timerError = false;
    string timerErrorMsg = "";

    datetime now = TimeCurrent();

    if(m_config.enableCompoundingTiers && m_compoundingTierManager.IsInitialized())
    {
        static datetime lastTierCheck = 0;
        if(lastTierCheck == 0 || (now - lastTierCheck) >= m_config.compoundingTierCheckIntervalSec)
        {
            m_compoundingTierManager.CheckTierTransition(m_unifiedRiskManager, m_positionSizer, m_tradeManager);
            lastTierCheck = now;
        }
    }

    // Periodic AI Health Check (every m_config.heartbeatInterval seconds, min 30)
    static datetime lastAIHealthCheck = 0;
    static datetime lastPythonBridgeCheck = 0;
    int healthCheckInterval = MathMax(30, m_config.heartbeatInterval);

    if(lastAIHealthCheck == 0 || (now - lastAIHealthCheck) >= healthCheckInterval)
    {
        if(m_config.enableAIMode)
        {
            string aiStatus = "[AI-DASHBOARD] ";
            CStrategyRegistry* aiStratReg = m_registryAggregator.GetStrategyRegistry();

            if(m_aiBrainReady)
            aiStatus += "TF:RDY | ";
        else
        aiStatus += "TF:OFF | ";

        if(m_aiEngineReady)
        aiStatus += "NN:RDY | ";
    else
    aiStatus += "NN:OFF | ";

    int activeAIModels = 0;
    if(aiStratReg != NULL)
    activeAIModels = aiStratReg.GetActiveAICount();
    aiStatus += "ENS:" + IntegerToString(activeAIModels) + "/4 | ";

    aiStatus += "MEM:OPTIMIZED";

    Print(aiStatus);
}

if(m_pythonBridge != NULL)
{
    SPythonBridgeHealthStatus bridgeStatus = m_pythonBridge.GetHealthStatus();
    string bridgeStatusStr = "[PYTHON-BRIDGE-DASHBOARD] ";
    bool skipDashboardLog = false;

    // Connection state �?differentiate by mode to avoid false CONN:ERROR
    if(m_config.pythonBridgeMode == PYTHON_BRIDGE_OFF)
    {
        bridgeStatusStr += "CONN:DISABLED | ";
    }
else
{
    switch(bridgeStatus.state)
    {
        case PYTHON_BRIDGE_CONNECTED:
        bridgeStatusStr += "CONN:OK | ";
        break;
        case PYTHON_BRIDGE_CONNECTING:
        bridgeStatusStr += "CONN:CONNECTING | ";
        break;
        case PYTHON_BRIDGE_DISCONNECTED:
        // In OBSERVE mode, disconnected is expected when no server runs
        if(m_config.pythonBridgeMode == PYTHON_BRIDGE_OBSERVE)
        {
            // Throttle NOT_CONFIGURED logs to every 300 seconds
            if(!m_pythonBridge.ShouldLogNotConfigured())
            {
                skipDashboardLog = true;
                break;
            }
            bridgeStatusStr += "CONN:NOT_CONFIGURED | ";
        }
    else
    bridgeStatusStr += "CONN:DISCONNECTED | ";
    break;
    case PYTHON_BRIDGE_ERROR:
    bridgeStatusStr += "CONN:ERROR | ";
    break;
}
}

if(!skipDashboardLog)
    {
        if(bridgeStatus.version.version != "")
        bridgeStatusStr += "VER:" + bridgeStatus.version.version + " | ";
    else
    bridgeStatusStr += "VER:UNKNOWN | ";

    bridgeStatusStr += "REQS:" + IntegerToString(bridgeStatus.request_count) + " | ";
    bridgeStatusStr += "OK:" + IntegerToString(bridgeStatus.success_count) + " | ";
    bridgeStatusStr += "ERR:" + IntegerToString(bridgeStatus.error_count);

    string corrId = CCorrelationIdGenerator::Generate("PYTHON");
    CJsonLogger::LogInfo("PYTHON-BRIDGE", bridgeStatusStr, "PYTHON_BRIDGE_DASHBOARD", "", corrId, "");
    // AGENTS.md §6: [PYTHON-BRIDGE-DASHBOARD] log signature
    PrintFormat(FMT_PYTHON_BRIDGE_DASHBOARD, bridgeStatusStr);
    }
}

// Set the bridge readiness gate after the first successful health check
static bool s_firstHealthCheckDone = false;
if(!s_firstHealthCheckDone)
{
    bool pythonOk = true;
    if(m_config.pythonBridgeMode != PYTHON_BRIDGE_OFF && m_pythonBridge != NULL)
    {
        SPythonBridgeHealthStatus bridgeStatus = m_pythonBridge.GetHealthStatus();
        pythonOk = (bridgeStatus.state == PYTHON_BRIDGE_CONNECTED) ||
        (m_config.pythonBridgeMode == PYTHON_BRIDGE_OBSERVE && bridgeStatus.state == PYTHON_BRIDGE_DISCONNECTED);
    }
    bool dashboardOk = (m_dashboardBridge != NULL && m_dashboardBridge.IsEnabled());

    if(pythonOk && dashboardOk)
    {
        m_bridgesReady = true;
        s_firstHealthCheckDone = true;
        Print("[BRIDGE-READINESS] Both bridges healthy - readiness gate OPEN");
    }
else
{
    PrintFormat("[BRIDGE-READINESS] Waiting for bridges... Python OK=%s Dashboard OK=%s",
    pythonOk ? "true" : "false", dashboardOk ? "true" : "false");
}
}

lastAIHealthCheck = now;
}

// Periodic Python Bridge Check (every heartbeat timeout seconds)
if(m_config.pythonBridgeMode != PYTHON_BRIDGE_OFF && m_pythonBridge != NULL
&& (lastPythonBridgeCheck == 0 || (now - lastPythonBridgeCheck) >= m_config.pythonBridgeHeartbeatTimeoutSec))
{
    if(!CheckPointer(m_pythonBridge))
    {
        timerError = true;
        timerErrorMsg = "PythonBridge pointer invalid";
    }
else
{
    m_pythonBridge.SendHeartbeat();
}
lastPythonBridgeCheck = now;
}

if(m_dashboardBridge != NULL && m_dashboardBridge.IsEnabled() && m_bridgesReady
&& (m_lastPush == 0 || (now - m_lastPush) >= m_config.dashboardPushIntervalSec))
{
    // A push is a blocking WebRequest. Never start one on the way out: a call still in flight when the
    // EA is removed from the chart is the shape behind "Abnormal termination" 2 s into a teardown.
    if(!m_shuttingDown)
    {
        PublishDashboardSnapshot();
        m_dashboardBridge.PushState();
        m_lastPush = now;
    }
}

// OnTick delivers no tick when the chart symbol is quiet, and the spike windows cover the whole traded
// universe, so the 1 s timer drives the same path. The per-symbol window gate keeps the cost at one
// volume read per watched symbol per second either way.
ProcessTickSafetyLoop();

// Periodic chart object cleanup (every 5 minutes)
{
    static datetime s_lastChartObjCleanup = 0;
    if(s_lastChartObjCleanup == 0 || (now - s_lastChartObjCleanup) >= 300)
    {
        int totalBefore = ObjectsTotal(0);
        if(totalBefore > 400)
        {
            PrintFormat("[CHART-OBJECTS] WARNING: %d/500 objects �?cleanup triggered", totalBefore);
            for(int d = 0; d < ArraySize(m_drawingManagers); d++)
            {
                if(m_drawingManagers[d] != NULL)
                m_drawingManagers[d].CleanupOldObjects();
            }
        }
        s_lastChartObjCleanup = now;
    }
}

// Update EquityCurveManager on every timer tick
if(m_equityCurveManager != NULL)
m_equityCurveManager.Update(AccountInfoDouble(ACCOUNT_EQUITY));

// Update basket equity stop peak/DD tracking each timer tick
m_basketEquityStop.Update(AccountInfoDouble(ACCOUNT_EQUITY));

// Bar-level engine updates (Hurst, OU, Grid-Hurst bridge, Kalman, CPD, Four-State, VolTarget).
// m_gridRecovery is a by-value member, so GetPointer() is never NULL.
m_mathEngineHub.UpdateTimerEngines(m_config, GetPointer(m_gridRecovery));

ApplyHurstWeightModifiersToRegime();

// CVaR periodic logging (every 5 minutes)
datetime nowCvar = TimeCurrent();
if(m_lastCvarLogTime == 0 || (nowCvar - m_lastCvarLogTime) >= 300)
{
    double cvarValue = m_unifiedRiskManager.GetPortfolioRiskManager().GetCurrentCVaR();
    double absCvar = MathAbs(cvarValue);
    PrintFormat("[CVAR] Portfolio CVaR=%.2f%% at 95%% confidence", absCvar * 100.0);
    m_lastCvarLogTime = nowCvar;
}

// Periodic indicator handle auto-eviction (every 60 seconds)
static datetime s_lastIndicatorEviction = 0;
if(s_lastIndicatorEviction == 0 || (now - s_lastIndicatorEviction) >= 60)
{
    // 5 minutes was shorter than one evaluation cycle: strategies read a handle once per closed bar
    // (M15 = 15 min), so every handle was idle past the window, released, and re-created on the next
    // bar. Measured in the tester journal: 9,933 `Created ... handle=` lines in a 7-hour window over
    // only 457 distinct handle numbers, i.e. the cache was rebuilding itself continuously. A handle
    // is a symbol/timeframe/params identity - it is worth keeping for hours. The 50,000 cap in
    // CIndicatorManager still bounds the table.
    // No idle sweep: consumers cache handle numbers in members, so releasing an idle row hands them a dead (then reused) handle.
    s_lastIndicatorEviction = now;
}

// Process pending async trade confirmations and timeouts
    m_tradeManager.CheckAsyncTimeouts();

    // Drain the executor's confirmation queue: Execute() queues every fill for
    // history-based resolution, so without this the queue only ever grows.
    m_tradeExecutor.CheckPendingConfirmations();

    // Emit heartbeat diagnostics
    static datetime s_lastHeartbeat = 0;
    if(s_lastHeartbeat == 0 || (now - s_lastHeartbeat) >= m_config.heartbeatInterval)
    {
        // Scan cost as a reading, not as 15k journal lines: average and worst cycle since the last
        // heartbeat. A second line is only worth printing when the budget is being spent, so the
        // operator sees the slow path without having to grep the DEBUG perf metrics.
        if(m_heartbeat.GetScanCostSamples() > 0)
        {
            PrintFormat("[SCAN-COST] cycles=%I64u | avgUs=%I64u | maxUs=%I64u",
                        m_heartbeat.GetScanCostSamples(), m_heartbeat.GetScanCostAvgUs(), m_heartbeat.GetScanCostMaxUs());
            m_heartbeat.ResetScanCost();
        }
        m_heartbeat.Emit(GetPointer(m_diagnosticsManager), m_spikeMonitor.IsPaused());
        s_lastHeartbeat = now;

        // Scoreboard durability on the same cadence: counters and bounded health history, so a restart does not
        // erase what the roster learned. Small file (rows = strategies x symbols), so this is not a
        // hot-path cost; it is throttled to every 5 minutes rather than every heartbeat.
        static datetime s_lastScoreboardSave = 0;
        if(s_lastScoreboardSave == 0 || (now - s_lastScoreboardSave) >= 300)
        {
            PersistStrategyScoreboard();
            s_lastScoreboardSave = now;
        }
    }
    
    m_configReloader.CheckAndReload();
    if(m_configReloader.ConsumeReloaded())
        ApplyLiveConfigOverrides(m_configReloader.GetCurrentConfig());
    m_riskDashboard.OnTimer();
    m_symbolHealth.OnTick(_Symbol);
    m_symbolHealth.CheckAllSymbols(m_config.symbolsToTrade);
    
    SUnifiedRiskSnapshot riskSnap = m_unifiedRiskManager.GetSnapshot();
    double portfolioRisk = riskSnap.portfolioRiskPercent;
    double dailyRisk = riskSnap.dailyRiskUsedPercent;
    double drawdown = riskSnap.currentDrawdownPercent;
    int posTotal = GetEAPositionCount();
    int posLimit = m_config.maxPositionsTotal;
    double marginUsed = AccountInfoDouble(ACCOUNT_MARGIN) > 0 ? 
                        (AccountInfoDouble(ACCOUNT_MARGIN) - AccountInfoDouble(ACCOUNT_MARGIN_FREE)) / AccountInfoDouble(ACCOUNT_MARGIN) * 100 : 0;
    double freeMargin = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
    double equity = AccountInfoDouble(ACCOUNT_EQUITY);
    double balance = AccountInfoDouble(ACCOUNT_BALANCE);
    double unrealized = equity - balance;
    string eaMode = EnumToString(m_config.eaMode);
    
    m_riskDashboard.UpdateMetrics(portfolioRisk, dailyRisk, drawdown, posTotal, posLimit, 
                                  marginUsed, freeMargin, eaMode, equity, balance, unrealized);

    ProcessTradingLogic(true);  // true = called from timer
}

// Update risk parameters from input changes
void UpdateRiskParametersFromOverrides(double maxRiskPerTrade, double maxDailyRisk,
double maxPortfolioRisk, double maxDrawdown,
double dailyLossLimitPercent,
bool allowMinLotRoundUp, double minLotRiskMultiplier,
bool scaleLotToSymbolBudget,
bool enableCompoundingTiers, bool updateRiskEnvelope)
{
    // Live inputs may tighten the startup envelope; tier presets may only reduce the resulting limits.
    bool compoundingPolicyChanged = enableCompoundingTiers != m_config.enableCompoundingTiers;
    if(updateRiskEnvelope && !m_unifiedRiskManager.UpdateOperatorRiskEnvelope(maxRiskPerTrade, maxDailyRisk,
                                                                              maxPortfolioRisk, maxDrawdown,
                                                                              dailyLossLimitPercent))
    {
        Print("[RISK-OVERRIDE] rejected: risk manager is not initialized");
        return;
    }

    if(updateRiskEnvelope)
    {
        m_config.maxRiskPerTrade = maxRiskPerTrade;
        m_config.maxDailyRisk = maxDailyRisk;
        m_config.maxPortfolioRisk = maxPortfolioRisk;
        m_config.maxDrawdown = maxDrawdown;
        m_config.dailyLossLimitPercent = dailyLossLimitPercent;
        m_unifiedRiskManager.SetBaseRiskPerTrade(maxRiskPerTrade);
    }
    m_config.allowMinLotRoundUp = allowMinLotRoundUp;
    m_config.minLotRiskMultiplier = minLotRiskMultiplier;
    m_config.scaleLotToSymbolBudget = scaleLotToSymbolBudget;
    m_config.enableCompoundingTiers = enableCompoundingTiers;

    bool reapplyTierPolicy = updateRiskEnvelope || compoundingPolicyChanged;
    if(reapplyTierPolicy)
    {
        m_riskTierManager.ApplyToRiskManager(m_unifiedRiskManager, &m_performanceAnalytics,
        m_config.maxDailyRisk, m_config.maxPortfolioRisk,
        m_config.maxDrawdown * 0.7, m_config.maxDrawdown,
        m_config.dailyLossLimitPercent);
        SPositionSizingParams updatedSizingParams = m_positionSizer.GetParameters();
        updatedSizingParams.riskPercent = MathMin(m_config.maxRiskPerTrade,
                                                   m_unifiedRiskManager.GetActiveRiskPerTradePercent());
        if(!m_positionSizer.SetParameters(updatedSizingParams))
            Print("[RISK-OVERRIDE] WARNING: failed to apply the operator-capped risk to PositionSizer");
    }

    m_positionSizer.SetAllowMinLotRoundUp(allowMinLotRoundUp);
    m_positionSizer.SetMinLotRiskMultiplier(m_config.EffectiveMinLotRiskMultiplier());
    m_unifiedRiskManager.SetMinLotRoundupPolicy(allowMinLotRoundUp, minLotRiskMultiplier);
    m_unifiedRiskManager.SetScaleLotToSymbolBudget(scaleLotToSymbolBudget);

    if(enableCompoundingTiers && !m_compoundingTierManager.IsInitialized())
    {
        if(!m_compoundingTierManager.Initialize(true))
        {
            m_config.enableCompoundingTiers = false;
            Print("[RISK-OVERRIDE] compounding enable rejected: tier manager initialization failed");
        }
    }

    if(m_compoundingTierManager.IsInitialized())
    {
        m_compoundingTierManager.SetAutoSwitch(m_config.enableCompoundingTiers);
        if(m_config.enableCompoundingTiers && reapplyTierPolicy)
        {
            m_compoundingTierManager.ApplyTierToRiskManager(m_unifiedRiskManager);
            m_compoundingTierManager.ApplyTierToPositionSizer(m_positionSizer, m_unifiedRiskManager);
        }
    }

    SUnifiedRiskConfig effectiveRiskConfig;
    m_unifiedRiskManager.CopyRiskConfig(effectiveRiskConfig);
    m_lifecycleManager.SetDailyRiskBudgetPercent(effectiveRiskConfig.maxDailyRiskPercent);
    SPositionSizingParams effectiveSizingParams = m_positionSizer.GetParameters();
    PrintFormat("[RISK-OVERRIDE] applied perTrade=%.2f%% daily=%.2f%% portfolio=%.2f%% | effective sizerPerTrade=%.2f%% daily=%.2f%% portfolio=%.2f%% | dd=%.1f%% dailyLoss=%.1f%% roundUp=%s roundupCap=%.1f symbolLotCap=%s compounding=%s",
        m_config.maxRiskPerTrade, m_config.maxDailyRisk, m_config.maxPortfolioRisk,
        effectiveSizingParams.riskPercent, effectiveRiskConfig.maxDailyRiskPercent,
        effectiveRiskConfig.maxPortfolioRiskPercent, m_config.maxDrawdown, m_config.dailyLossLimitPercent,
        allowMinLotRoundUp ? "true" : "false", m_config.EffectiveMinLotRiskMultiplier(),
        scaleLotToSymbolBudget ? "true" : "false",
        m_config.enableCompoundingTiers ? "true" : "false");
    }

    // Apply MQL5\Files\Config\live_overrides.json after a detected content change. Every key is read with the
    // running value as its default, so a file that omits a key cannot zero a ceiling it never mentions.
    void ApplyLiveConfigOverrides(const string json)
    {
        if(json == "")
            return;

        double riskPerTrade = CLiveConfigReloader::GetDouble(json, "risk.maxRiskPerTrade", m_config.maxRiskPerTrade);
        double dailyRisk = CLiveConfigReloader::GetDouble(json, "risk.maxDailyRisk", m_config.maxDailyRisk);
        double portfolioRisk = CLiveConfigReloader::GetDouble(json, "risk.maxPortfolioRisk", m_config.maxPortfolioRisk);
        double maxDD = CLiveConfigReloader::GetDouble(json, "risk.maxDrawdown", m_config.maxDrawdown);
        double dailyLoss = CLiveConfigReloader::GetDouble(json, "risk.dailyLossLimitPercent", m_config.dailyLossLimitPercent);
        bool roundUp = CLiveConfigReloader::GetBool(json, "risk.allowMinLotRoundUp", m_config.allowMinLotRoundUp);
        double roundupCap = CLiveConfigReloader::GetDouble(json, "risk.minLotRiskMultiplier", m_config.minLotRiskMultiplier);
        bool symbolLotCap = CLiveConfigReloader::GetBool(json, "risk.scaleLotToSymbolBudget", m_config.scaleLotToSymbolBudget);
        bool compounding = CLiveConfigReloader::GetBool(json, "risk.enableCompoundingTiers", m_config.enableCompoundingTiers);

        bool riskEnvelopeChanged = m_unifiedRiskManager.IsOperatorRiskEnvelopeDifferent(
                                      riskPerTrade, dailyRisk, portfolioRisk, maxDD, dailyLoss);
        bool riskSettingsChanged = riskEnvelopeChanged ||
                                  roundUp != m_config.allowMinLotRoundUp ||
                                  MathAbs(roundupCap - m_config.minLotRiskMultiplier) > 0.00000001 ||
                                  symbolLotCap != m_config.scaleLotToSymbolBudget ||
                                  compounding != m_config.enableCompoundingTiers;

        if(StringFind(json, "\"riskTier\"") >= 0)
            Print("[LIVE-CONFIG] risk.riskTier ignored | choose the startup input and reinitialize to change tier policy");

        if(StringFind(json, "\"weights\"") >= 0 ||
           StringFind(json, "\"thresholds\"") >= 0 ||
           StringFind(json, "\"symbols\"") >= 0 ||
           StringFind(json, "\"ai\"") >= 0 ||
           StringFind(json, "\"engines\"") >= 0)
            Print("[LIVE-CONFIG] strategy settings ignored | supported keys are risk.* only");

        if(riskSettingsChanged)
        {
            PrintFormat("[LIVE-CONFIG-RISK] changed perTrade=%.2f->%.2f | daily=%.1f->%.1f | portfolio=%.1f->%.1f | maxDD=%.1f->%.1f | dailyLoss=%.1f->%.1f | roundUp=%s->%s | cap=%.1f->%.1f | symbolLotCap=%s->%s | compounding=%s->%s",
                        m_config.maxRiskPerTrade, riskPerTrade,
                        m_config.maxDailyRisk, dailyRisk,
                        m_config.maxPortfolioRisk, portfolioRisk,
                        m_config.maxDrawdown, maxDD,
                        m_config.dailyLossLimitPercent, dailyLoss,
                        m_config.allowMinLotRoundUp ? "yes" : "no", roundUp ? "yes" : "no",
                        m_config.minLotRiskMultiplier, roundupCap,
                        m_config.scaleLotToSymbolBudget ? "yes" : "no", symbolLotCap ? "yes" : "no",
                        m_config.enableCompoundingTiers ? "yes" : "no", compounding ? "yes" : "no");
            UpdateRiskParametersFromOverrides(riskPerTrade, dailyRisk, portfolioRisk, maxDD, dailyLoss,
                                             roundUp, roundupCap, symbolLotCap, compounding, riskEnvelopeChanged);
        }
        else
        {
            Print("[LIVE-CONFIG-RISK] no supported risk values changed; runtime state preserved");
        }

        // Edge-triggered so a file left at true cannot re-arm trading while the operator edits something else.
        bool resetAsk = CLiveConfigReloader::GetBool(json, "risk.resetCircuitBreaker", false);
        if(resetAsk && !m_liveCfgBreakerResetSeen)
        {
            m_unifiedRiskManager.ResetCircuitBreaker();
            PrintFormat("[RISK-CIRCUIT-BREAKER] manual reset via live config | equity=%.2f re-baselined as peak | trading re-armed | set risk.resetCircuitBreaker false before the next edit",
                        AccountInfoDouble(ACCOUNT_EQUITY));
        }
        m_liveCfgBreakerResetSeen = resetAsk;
    }


    bool PreflightChecks(const string corrId)
    {
        if(m_unifiedRiskManager.IsEmergencyCloseRequested())
        {
            PrintFormat("[EMERGENCY-CLOSE] Circuit breaker emergency close requested - closing all positions");
            m_tradeManager.CloseAllPositions("", "Emergency close", m_config.emergencyFlattenAllAccountPositions);
            m_unifiedRiskManager.ResetEmergencyCloseRequested();
            CJsonLogger::ClearCorrelationId();
            return false;
        }

        // Basket equity stop close-on-breach sweep (magic-filtered; manual positions safe)
        if(m_basketEquityStop.ShouldCloseBasket())
            m_basketEquityStop.CloseBasket();

        if(!m_systemInitialized || !m_tradingEnabled)
        {
            CJsonLogger::ClearCorrelationId();
            return false;
        }
    
        return true;
    }

    void RefreshRuntimeState()
    {
        m_unifiedRiskManager.RefreshRuntimeState();

        UpdateDailyProfitTarget();
        m_unprotectedTracker.AttemptRemediation();

        // Persist circuit-breaker state on the runtime cadence (30 s throttle inside) for crash recovery.
        PersistRiskRuntimeState(false);
    }

    // Per-strategy performance history, keyed by symbol+strategy. Restored periodically and at teardown,
    // so singleton health scores retain their bounded history across restarts.
    void RestoreStrategyScoreboard()
    {
        if(ArraySize(m_enterpriseManagers) <= 0)
            return;
        CStrategyScoreboard::Load(m_enterpriseManagers, ArraySize(m_enterpriseManagers));
    }

    void PersistStrategyScoreboard()
    {
        if(!m_systemInitialized || ArraySize(m_enterpriseManagers) <= 0)
            return;
        CStrategyScoreboard::Save(m_enterpriseManagers, ArraySize(m_enterpriseManagers));
        // The compounding watermark travels with it: a restart that forgets the tier history lowers
        // the milestone baseline to the equity at restart, which is the state before this batch.
        if(m_compoundingTierManager.IsInitialized())
            m_compoundingTierManager.Save();
    }

    void ProcessAISubsystems()
    {
        // NN online learning is driven via CRegistryAggregator, which owns the CNeuralNetRegistry.
        if(m_config.enableAIMode && m_config.enableNeuralNetwork && m_config.enableNNOnlineTraining)
        {
            m_registryAggregator.TickNeuralNetOnlineLearning();
        }

        if(m_config.enableAIMode && m_aiEngine != NULL)
        {
            m_aiEngine.ProcessAdaptation();
        }

        if(m_aiFeedbackReady)
        {
            m_aiFeedback.CheckAutomaticRetraining();

            SAIModelMetrics aiMetrics = m_aiFeedback.GetCurrentMetrics();
            for(int m = 0; m < ArraySize(m_enterpriseManagers); m++)
            {
                if(m_enterpriseManagers[m] != NULL)
                {
                    // Feeds the AI weight-adaptation sync path back into the managers.
                    if(m_config.enableNeuralNetwork)
                    m_enterpriseManagers[m].UpdateAIPerformanceMetrics("Neural Network AI", aiMetrics);
                    if(m_config.enableTransformer)
                    m_enterpriseManagers[m].UpdateAIPerformanceMetrics("Transformer AI", aiMetrics);
                    if(m_config.enableEnsemble)
                    m_enterpriseManagers[m].UpdateAIPerformanceMetrics("Ensemble AI", aiMetrics);
                    if(m_config.enableOnnxAI)
                    m_enterpriseManagers[m].UpdateAIPerformanceMetrics("ONNX AI", aiMetrics);
                }
            }
        }
    }

    void DetectNewBarsPerSymbol()
    {
        ProcessNewBars();
    }

    void RunSignalEvaluationCycle(const string cycleCorrId)
    {
        GenerateAndProcessSignals(cycleCorrId);
    }

    void PostConsensusFiltering()
    {
        UpdateAIVoteActivity();
    }

    void ManageOpenPositions()
    {
        // The configured exit authority. CPositionManager is never configured and its
        // signal-reversal exit is a stub; it still owns the position-state registry.
        m_lifecycleManager.ManagePositions();

        ProcessClosedPositionsForNNTraining();
    }

    void ProcessTradingLogic(bool fromTimer)
{
    // Generate correlation ID for this trading cycle
    string cycleCorrId = CCorrelationIdGenerator::Generate("CYCLE");
    CJsonLogger::SetCorrelationId(cycleCorrId);
    
    if(!PreflightChecks(cycleCorrId))
    {
        return;
    }

    RefreshRuntimeState();

    ProcessAISubsystems();

    DetectNewBarsPerSymbol();

    RunSignalEvaluationCycle(cycleCorrId);

    PostConsensusFiltering();

    ManageOpenPositions();
    
    CJsonLogger::ClearCorrelationId();
}

    // Process closed positions and link them to NN predictions for online training.
//--- Trade-linked labels. The reservation marks one neural-net observation as belonging to a
//--- trade; it is taken immediately before the send so no aborted candidate can leave a tagged
//--- entry behind, and released again if the fill never resolves to a position.
bool ReserveNeuralNetPrediction(const string symbol, const ENUM_TRADE_SIGNAL signal, string &predictionIdOut)
{
    predictionIdOut = "";
    int nnCount = ArraySize(m_neuralNetStrategies);
    for(int i = 0; i < nnCount && i < ArraySize(m_neuralNetStrategySymbols); i++)
    {
        if(m_neuralNetStrategies[i] == NULL || m_neuralNetStrategySymbols[i] != symbol)
            continue;
        if(!m_neuralNetStrategies[i].IsOnlineTrainingEnabled())
            return false;

        string pid = "";
        if(!m_neuralNetStrategies[i].ReservePredictionForSignal(signal, pid) || pid == "")
            return false;

        predictionIdOut = pid;
        return true;
    }
    return false;
}

void ReleaseNeuralNetPrediction(const string symbol, const string predictionId)
{
    if(predictionId == "")
        return;

    int nnCount = ArraySize(m_neuralNetStrategies);
    for(int i = 0; i < nnCount && i < ArraySize(m_neuralNetStrategySymbols); i++)
    {
        if(m_neuralNetStrategies[i] == NULL || m_neuralNetStrategySymbols[i] != symbol)
            continue;
        m_neuralNetStrategies[i].ReleasePredictionReservation(predictionId);
        return;
    }
}

    void ProcessClosedPositionsForNNTraining()
    {
        ulong positionIds[];
        double profits[];
        string predictionIds[];
        string intentIds[];

        int closedCount = m_attributionManager.GetPendingCloseProfits(positionIds, profits, predictionIds, intentIds);
        if(closedCount <= 0)
            return;

        for(int i = 0; i < closedCount; i++)
        {
            // Every row is consumed, linked to a prediction or not: a row left behind is re-read
            // on each cycle forever, and an indicator trade has no consumer at all.
            m_attributionManager.ConsumePendingCloseProfit(positionIds[i]);

            PrintFormat("[INTENT-OUTCOME] intent_id=%s | stage=POSITION_CLOSED | outcome=REALIZED | position_id=%I64u | net_profit=%.2f | matched=%s",
                        intentIds[i] == "" ? "UNTRACKED" : intentIds[i],
                        positionIds[i], profits[i], intentIds[i] == "" ? "false" : "true");
            if(intentIds[i] != "")
                CIntentTrace::LogStage(intentIds[i], "", "POSITION_CLOSED", "REALIZED",
                                       StringFormat("position_id=%I64u net_profit=%.2f", positionIds[i], profits[i]));
            m_attributionManager.RemoveIntentPositionMap(positionIds[i]);

            string predId = predictionIds[i];
            if(predId != "")
            {
                // Tagged whether or not the net is training yet - the trade-linked count is what the
                // bootstrap guard reads before the first training run.
                for(int nnIdx = 0; nnIdx < ArraySize(m_neuralNetStrategies); nnIdx++)
                {
                    CNeuralNetworkStrategy* nn = m_neuralNetStrategies[nnIdx];
                    if(nn == NULL)
                        continue;

                    if(nn.UpdateTradeResultByPredictionId(predId, profits[i]))
                    {
                        PrintFormat("[NN-TRAINING] Updated trade result for prediction %s: profit=%.2f",
                                    predId, profits[i]);
                        break;
                    }
                }
            }

            m_attributionManager.RemovePositionState(positionIds[i]);
        }
    }

void ProcessSpikeHunterTickFeed()
{
    if(!m_config.spikeHunterEnabled || !m_spikeFeedReady || m_shuttingDown ||
       ArraySize(m_spikeTickCursors) != m_managerCount ||
       ArraySize(m_spikeTickCursorCounts) != m_managerCount)
        return;

    uint pollNowMs = EAClockMs();
    if(pollNowMs - m_spikeFeedLastPollMs < 50)
        return;
    m_spikeFeedLastPollMs = pollNowMs;

    datetime now = TimeGMT() + m_spikeBrokerUtcOffsetSec;
    const int maxStaleTickAgeSec = 1;
    int secondsSinceLastTrade = (int)(now - m_lastTradeTime);
    bool cooldownBlocked = (secondsSinceLastTrade < m_config.minSecondsBetweenTrades && m_lastTradeTime > 0);
    bool entriesAllowed = m_tradingEnabled && m_dependenciesValid &&
                          TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) &&
                          MQLInfoInteger(MQL_TRADE_ALLOWED) &&
                          !m_unifiedRiskManager.IsEmergencyCloseRequested() &&
                          !m_unifiedRiskManager.HasUnprotectedPositions() &&
                          !m_spikeMonitor.IsPaused() &&
                          !m_profitGuard.IsTradingHalted() &&
                          !m_basketEquityStop.IsHaltActive() &&
                          !cooldownBlocked &&
                          GetEAPositionCount() < m_config.maxPositionsTotal;

    for(int si = 0; si < m_managerCount; si++)
    {
        string symbol = m_enterpriseManagerSymbols[si];
        if(symbol == "")
        {
            continue;
        }

        MqlTick ticks[];
        int copied = CopyTicks(symbol, ticks, COPY_TICKS_ALL, 0, 256);
        if(copied > 0 && (ulong)ticks[copied - 1].time_msc == m_spikeTickCursors[si])
            m_spikeTickCursorCounts[si] = MathMin(m_spikeTickCursorCounts[si], copied);
        for(int i = 0; i < copied; i++)
        {
            MqlTick tick = ticks[i];
            if(tick.time_msc <= 0)
                continue;
            ulong tickTimeMs = (ulong)tick.time_msc;

            if(m_spikeTickCursors[si] == 0)
            {
                if(i != copied - 1)
                    continue;
                m_spikeTickCursors[si] = tickTimeMs;
                m_spikeTickCursorCounts[si] = copied;
            }
            else
            {
                if(tickTimeMs < m_spikeTickCursors[si] ||
                   (tickTimeMs == m_spikeTickCursors[si] && i < m_spikeTickCursorCounts[si]))
                    continue;
                if(tickTimeMs > m_spikeTickCursors[si])
                    m_spikeTickCursorCounts[si] = 0;
                m_spikeTickCursors[si] = tickTimeMs;
                m_spikeTickCursorCounts[si] = i + 1;
            }

            if(tick.bid <= 0.0 || tick.ask <= 0.0)
                continue;
            if(tick.time < now - maxStaleTickAgeSec)
                continue;
            if(!entriesAllowed)
                continue;

            bool result = m_spikeHunter.ProcessTick(symbol, tick.bid, tick.ask, tick.time);
            if(result || m_spikeHunter.WasLastSubmissionUncertain() ||
               m_spikeHunter.WasLastSubmissionAttempted())
            {
                m_lastTradeTime = now;
                entriesAllowed = false;
            }
        }
    }
}

void ProcessTickSafetyLoop()
{
    m_spikeMonitor.ReleasePauseIfExpired();

    // Drawdown halt and the flatten sweep live in CRiskCircuitBreaker and OnTick's emergency-close
    // sites: this path holds new entries only, so a spike event cannot become a second flatten authority.
    int alarms = m_spikeMonitor.EvaluateSpikes(m_config.syntheticSpikeVelocityMultiplier,
                                               m_config.spikeConfirmWindows,
                                               m_config.syntheticSpikePauseSeconds);
    if(alarms > 0)
        m_heartbeat.IncSyntheticSpikeEvents((ulong)alarms);

    ProcessSpikeHunterTickFeed();
}

// OnTradeTransaction forwarder: confirms filled async scalp orders into the position tracker (no-op when none pending).
void ProcessScalpDealConfirmed(const ulong dealTicket, const ulong orderTicket)
{
    if(m_config.enableScalpEngine && m_scalpEngine.IsInitialized())
        m_scalpEngine.OnDealConfirmed(dealTicket, orderTicket);
}

// Closed-trade feedback: the EA's OnTradeTransaction routes DEAL_ADD here, fanning out to every symbol manager
// for per-strategy attribution and, on full closes of EA-owned positions, feeding CPerformanceAnalytics::
// RecordClosedTrade - sole writer of the win-rate/PF/momentum stats that live lot scaling and risk snapshots read.

bool IsEAPositionIdOpen(const ulong positionId)
{
    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        ulong ticket = PositionGetTicket(i);
        if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
        if((ulong)PositionGetInteger(POSITION_IDENTIFIER) == positionId) return true;
    }
    return false;
}

void RemoveExecutedTradeProvenance(const int index)
{
    if(index < 0 || index >= m_execProvCount) return;
    for(int i = index; i < m_execProvCount - 1; i++)
    {
        m_execProvPositionIds[i]   = m_execProvPositionIds[i + 1];
        m_execProvManagerIdx[i]    = m_execProvManagerIdx[i + 1];
        m_execProvContributorCsv[i] = m_execProvContributorCsv[i + 1];
        m_execProvIndicesCsv[i]    = m_execProvIndicesCsv[i + 1];
    }
    m_execProvCount--;
    ArrayResize(m_execProvPositionIds, m_execProvCount);
    ArrayResize(m_execProvManagerIdx, m_execProvCount);
    ArrayResize(m_execProvContributorCsv, m_execProvCount);
    ArrayResize(m_execProvIndicesCsv, m_execProvCount);
}

void RecordExecutedTradeProvenance(const ulong positionId, const int managerIdx,
                                   const string contributorSummary, const int &strategyIndices[])
{
    if(positionId == 0 || contributorSummary == "") return;
    if(managerIdx < 0 || managerIdx >= m_managerCount) return;

    // Ring cap: drop oldest when full.
    if(m_execProvCount >= 512)
        RemoveExecutedTradeProvenance(0);

    int n = m_execProvCount;
    ArrayResize(m_execProvPositionIds, n + 1);
    ArrayResize(m_execProvManagerIdx, n + 1);
    ArrayResize(m_execProvContributorCsv, n + 1);
    ArrayResize(m_execProvIndicesCsv, n + 1);
    m_execProvPositionIds[n] = positionId;
    m_execProvManagerIdx[n] = managerIdx;
    m_execProvContributorCsv[n] = contributorSummary;

    string idxCsv = "";
    for(int i = 0; i < ArraySize(strategyIndices); i++)
    {
        if(i > 0) idxCsv += ",";
        idxCsv += IntegerToString(strategyIndices[i]);
    }
    m_execProvIndicesCsv[n] = idxCsv;
    m_execProvCount++;
}

void FeedAuthorityOutcome(const ulong positionId, const double netProfit)
{
    int found = -1;
    for(int i = 0; i < m_execProvCount; i++)
    {
        if(m_execProvPositionIds[i] == positionId) { found = i; break; }
    }
    if(found < 0) return;

    int managerIdx           = m_execProvManagerIdx[found];
    string contributorCsv    = m_execProvContributorCsv[found];
    string indicesCsv        = m_execProvIndicesCsv[found];
    RemoveExecutedTradeProvenance(found);

    // Rebuild the strategy-index array for ExtractAIName.
    string parts[];
    int partsCount = StringSplit(indicesCsv, ',', parts);
    int strategyIndices[];
    ArrayResize(strategyIndices, 0);
    for(int p = 0; p < partsCount; p++)
    {
        if(parts[p] == "") continue;
        int n2 = ArraySize(strategyIndices) + 1;
        ArrayResize(strategyIndices, n2);
        strategyIndices[n2 - 1] = (int)StringToInteger(parts[p]);
    }

    if(managerIdx < 0 || managerIdx >= m_managerCount || m_enterpriseManagers[managerIdx] == NULL) return;
    if(ArraySize(strategyIndices) == 0) return;

    // Approximate R: profit against one unit of configured per-trade risk on current equity;
    // a consistent denominator is enough for the resolver's promote/demote thresholds.
    double riskMoney = AccountInfoDouble(ACCOUNT_EQUITY) * m_config.maxRiskPerTrade / 100.0;
    double profitR = (riskMoney > 0.0) ? netProfit / riskMoney : 0.0;
    bool isWin = (netProfit > 0.0);

    m_liveAuthority.SetStrategyManager(m_enterpriseManagers[managerIdx]);
    string aiName = m_liveAuthority.ExtractAIName(contributorCsv, strategyIndices);
    if(aiName == "") return;

    m_liveAuthority.RecordOutcome(aiName, profitR);
    PrintFormat("[AUTHORITY-LEARN] %s | profit=%.2f | R=%.2f | win=%s", aiName, netProfit, profitR, isWin ? "Y" : "N");
}

void ProcessManagerTradeTransactions(const MqlTradeTransaction &trans,
                                     const MqlTradeRequest &request,
                                     const MqlTradeResult &result)
{
    // Per-strategy fan-out: attribution pop and exact-singleton performance feedback.
    // Each manager filters by its own symbol/magic internally.
    for(int i = 0; i < m_managerCount; i++)
    {
        if(m_enterpriseManagers[i] == NULL) continue;
        m_enterpriseManagers[i].OnTradeTransaction(trans, request, result);
    }

    // Account-level feeds, on full closes of EA-owned positions only.
    if(trans.type != TRADE_TRANSACTION_DEAL_ADD || trans.deal == 0) return;
    if(!HistoryDealSelect(trans.deal)) return;

    long magic = HistoryDealGetInteger(trans.deal, DEAL_MAGIC);
    if(!m_tradeManager.IsEAOwnedMagic(magic)) return;

    ENUM_DEAL_ENTRY entryType = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(trans.deal, DEAL_ENTRY);
    if(entryType != DEAL_ENTRY_OUT && entryType != DEAL_ENTRY_OUT_BY && entryType != DEAL_ENTRY_INOUT) return;

    ulong positionId = (ulong)HistoryDealGetInteger(trans.deal, DEAL_POSITION_ID);
    if(positionId == 0 || IsEAPositionIdOpen(positionId)) return; // skip partial closes

    double netProfit = HistoryDealGetDouble(trans.deal, DEAL_PROFIT)
                     + HistoryDealGetDouble(trans.deal, DEAL_SWAP)
                     + HistoryDealGetDouble(trans.deal, DEAL_COMMISSION);

    m_performanceAnalytics.RecordClosedTrade(trans.deal, netProfit);
    FeedAuthorityOutcome(positionId, netProfit);

    // The neural net's trade-linked label queue: ProcessClosedPositionsForNNTraining drains this
    // each cycle and resolves the prediction from the position map, so the close is the only place
    // the realized result can be attached.
    m_attributionManager.AccumulatePendingCloseProfit(positionId, netProfit);
}

// Scalp symbol allowlist: "" means every symbol. Entries are the broker's own names, comma-separated,
// trimmed; a name that does not match exactly does not grant the symbol (no substring matching, so
// "Volatility 75 Index" does not also enable "Volatility 75 Index 2").
bool IsScalpSymbolAllowed(const string symbol)
{
    string csv = m_config.scalpSymbolsCsv;
    if(csv == "")
        return true;

    int len = StringLen(csv);
    int start = 0;
    for(int i = 0; i <= len; i++)
    {
        if(i == len || StringGetCharacter(csv, i) == 44)   // 44 = ','
        {
            string item = StringSubstr(csv, start, i - start);
            StringTrimLeft(item);
            StringTrimRight(item);
            if(item != "" && item == symbol)
                return true;
            start = i + 1;
        }
    }
    return false;
}

void ProcessScalpFastPath()
{
    if(m_config.enableScalpEngine && m_scalpEngine.IsInitialized())
    {
        // The cache must be refreshed here or entry decisions run on init-time snapshots forever:
        // UpdateOnNewBar self-throttles to new bars per symbol, UpdateTickValues only reads quotes.
        m_scalpCache.UpdateOnNewBar();
        m_scalpCache.UpdateTickValues();

        // Drive the scalp lifecycle BEFORE scanning for new entries: open scalps need their 1R partial /
        // breakeven / trailing management and async orders need confirmation or timeout reconciliation.
        // ManageScalpPositions owns the single tracking synchronization for this pass.
        m_scalpEngine.ManageScalpPositions();
        m_scalpEngine.CheckPendingAsyncOrders();

        // Basket equity stop halts NEW scalp entries; existing scalps are already managed above.
        if(m_basketEquityStop.IsHaltActive())
            return;

        for(int si = 0; si < m_managerCount; si++)
        {
            string symbol = m_enterpriseManagerSymbols[si];
            if(symbol == "")
            continue;

            // Symbol allowlist for the scalp engine (Batch 290). Empty CSV = every symbol, i.e. the old
            // behaviour. The list exists because symbol coverage, not stop arithmetic, is what moved the
            // measured book: with every symbol allowed the engine traded 2,265 fills for -2.588%.
            if(!IsScalpSymbolAllowed(symbol))
            continue;

            ENUM_TRADE_SIGNAL signal = TRADE_SIGNAL_NONE;
            double confidence = 0.0;
            double lotSize = 0.0;

            if(m_scalpEngine.ShouldEnterScalp(symbol, signal, confidence, lotSize))
            {
                if(m_scalpEngine.ExecuteScalpTrade(symbol, signal, lotSize, confidence))
                {
                    PrintFormat("[SCALP-FASTPATH] Executed %s scalp on %s | lot=%.2f | conf=%.2f",
                    signal == TRADE_SIGNAL_BUY ? "BUY" : "SELL",
                    symbol, lotSize, confidence);
                }
            else
            {
                PrintFormat("[SCALP-FASTPATH-FAILED] %s on %s | lot=%.2f",
                signal == TRADE_SIGNAL_BUY ? "BUY" : "SELL",
                symbol, lotSize);
            }
        }
    }
}
}

// Daily profit-target state lives in COrchestratorProfitGuard (held here by value).
void UpdateDailyProfitTarget()
{
    m_profitGuard.UpdateDailyProfitTarget(m_config);
}

void ProcessNewBars()
{
    // Route through the scan registry, which holds the bar state: GetScanScheduler() always
    // returned NULL and silently disabled OnNewBar, consensus-cache invalidation, AI adaptation.
    CScanSchedulerRegistry* scanReg = m_registryAggregator.GetScanRegistry();
    if(scanReg == NULL) return;

    for(int i = 0; i < m_managerCount; i++)
    {
        string symbol = m_enterpriseManagerSymbols[i];
        if(symbol == "" || m_enterpriseManagers[i] == NULL) continue;

        // Each strategy owns its bar schedule, independently of the evaluation bar used below.
        m_enterpriseManagers[i].ProcessDueNewBars(symbol);

        ENUM_TIMEFRAMES tf = m_enterpriseManagers[i].GetEvaluationTimeframe();
        if(tf == PERIOD_CURRENT)
            tf = m_enterpriseManagers[i].GetBaseTimeframe();

        datetime currentBar = iTime(symbol, tf, 0);
        if(currentBar <= 0 || !scanReg.CheckNewBar(symbol, currentBar)) continue;

        m_consensusCache.Invalidate(symbol);

        if(m_config.enableAIMode && m_aiEngine != NULL)
            m_aiEngine.ProcessAdaptation();

        if(m_aiFeedbackReady)
            m_aiFeedback.CheckAutomaticRetraining();
    }
}

void GenerateAndProcessSignals(const string cycleCorrId)
{
    ulong startTotal = GetMicrosecondCount();

    // This used to be a bare return. Nothing downstream runs, so [HEARTBEAT] scans=0 is the only trace,
    // and [ENTRY-GATE] cannot print because it sits below here - a book blocked on the trade switch was
    // indistinguishable from a book whose strategies were quiet.
    if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED))
    {
        static datetime s_lastTradeBlockLog = 0;
        if(TimeCurrent() - s_lastTradeBlockLog >= 60)
        {
            s_lastTradeBlockLog = TimeCurrent();
            PrintFormat("[TRADE-BLOCKED] scanning stopped | terminal=%s | program=%s | no consensus scan, candidate or send happens until both are allowed",
                        TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) ? "allowed" : "NOT-allowed",
                        MQLInfoInteger(MQL_TRADE_ALLOWED) ? "allowed" : "NOT-allowed");
        }
        return;
    }

    int secondsSinceLastTrade = (int)(TimeCurrent() - m_lastTradeTime);
    bool cooldownBlocked = (secondsSinceLastTrade < m_config.minSecondsBetweenTrades && m_lastTradeTime > 0);
    int eaPositions = GetEAPositionCount();
    bool positionLimitBlocked = (eaPositions >= m_config.maxPositionsTotal);
    bool unprotectedBlocked = m_unifiedRiskManager.HasUnprotectedPositions();
    bool spikePaused = m_spikeMonitor.IsPaused();

    bool canOpenNewTrades = !(cooldownBlocked || positionLimitBlocked || unprotectedBlocked || spikePaused || m_profitGuard.IsTradingHalted() || m_basketEquityStop.IsHaltActive());

    static datetime s_lastGateLog = 0;
    int sendsThisCycle = 0;
    const int cycleSendCap = MathMax(1, m_config.maxTradeSendsPerCycle);

    // Six independent refusals fused into one flag, and the only sign of any of them used to be the absence
    // of a trade. The blocking flag now names itself, throttled so a held cycle cannot flood the journal.
    if(!canOpenNewTrades)
    {
        if(TimeCurrent() - s_lastGateLog >= 15)
        {
            s_lastGateLog = TimeCurrent();
            string gate = "";
            if(cooldownBlocked)                            gate += "trade_cooldown ";
            if(positionLimitBlocked)                       gate += "position_limit ";
            if(unprotectedBlocked)                         gate += "unprotected_positions ";
            if(spikePaused)                                gate += "spike_pause ";
            if(m_profitGuard.IsTradingHalted())            gate += "profit_guard_halt ";
            if(m_basketEquityStop.IsHaltActive())          gate += "basket_equity_halt ";
            PrintFormat("[ENTRY-GATE] entries held this cycle | refused by=%s| eaPositions=%d/%d | secondsSinceLastTrade=%d",
                        gate, eaPositions, m_config.maxPositionsTotal, secondsSinceLastTrade);
        }
    }

        ulong startSignalGen = GetMicrosecondCount();
        CSignalGenerator::SSignalResult newBarSignals[];
        m_signalGenerator.GenerateSignals(EVAL_MODE_NEW_BAR, newBarSignals, cycleCorrId);
            ulong signalGenTime = GetMicrosecondCount() - startSignalGen;
            CJsonLogger::LogPerformance("EAOrchestrator", "GenerateAndProcessSignals_SignalGen_us", (double)signalGenTime, cycleCorrId);

    ulong startCandidateBuild = GetMicrosecondCount();
    int candidatesBuilt = 0;
    for(int i = 0; i < ArraySize(newBarSignals); i++)
    {
        if(!newBarSignals[i].evaluated)
            continue;

        m_heartbeat.IncScansAttempted();

        if(!newBarSignals[i].valid)
        {
            m_heartbeat.IncNoSignalCount();
            continue;
        }

        m_heartbeat.IncSignalsGenerated();

        if(!canOpenNewTrades)
        {
            CIntentTrace::LogStage(newBarSignals[i].intentId, m_enterpriseManagerSymbols[i],
                                   "ENTRY_GATE", "REJECT", "entry_disabled_or_risk_halt");
            continue;
        }

        // Both bounds are consumed by the sends below: `eaPositions` was read before the first order went
        // out, so one cycle could otherwise order every slot against a book measured at 14/15. Tested here
        // rather than at the send because a held slot must not reserve risk no position will ever take.
        if(sendsThisCycle >= cycleSendCap || eaPositions + sendsThisCycle >= m_config.maxPositionsTotal)
        {
            CIntentTrace::LogStage(newBarSignals[i].intentId, m_enterpriseManagerSymbols[i],
                                   "ENTRY_GATE", "REJECT",
                                   (sendsThisCycle >= cycleSendCap) ? "cycle_send_cap" : "position_total_cap");
            if(TimeCurrent() - s_lastGateLog >= 15)
            {
                s_lastGateLog = TimeCurrent();
                PrintFormat("[ENTRY-GATE] entry held mid-cycle | reason=%s | eaPositions=%d +%d/%d | sends=%d/%d",
                            (sendsThisCycle >= cycleSendCap) ? "cycle_send_cap" : "position_total",
                            eaPositions, sendsThisCycle, m_config.maxPositionsTotal,
                            sendsThisCycle, cycleSendCap);
            }
            continue;
        }

        string symbol = m_enterpriseManagerSymbols[i];
        CEnterpriseStrategyManager* manager = m_enterpriseManagers[i];
        if(manager == NULL)
        {
            CIntentTrace::LogStage(newBarSignals[i].intentId, symbol, "ENTRY_GATE", "REJECT", "strategy_manager_unavailable");
            continue;
        }

        // Batch 272: the symbol health monitor used to print "disabling trading" for every symbol
        // and nothing read it. This is the reader. A frozen feed cannot fill an order, but it can
        // still price a signal off stale bars, so the row is held here - and named here, throttled
        // once a minute, because a held symbol that says nothing is indistinguishable from a quiet
        // strategy.
        if(!m_symbolHealth.IsHealthy(symbol))
        {
            CIntentTrace::LogStage(newBarSignals[i].intentId, symbol, "ENTRY_GATE", "REJECT", "symbol_feed_unhealthy");
            static datetime s_lastFeedHoldLog = 0;
            if(TimeCurrent() - s_lastFeedHoldLog >= 60)
            {
                s_lastFeedHoldLog = TimeCurrent();
                const SSymbolHealth feed = m_symbolHealth.GetHealth(symbol);
                // lastTickTime == 0 means never quoted; TimeCurrent() - 0 is the epoch, not an age.
                const string ageText = (feed.lastTickTime > 0)
                                       ? StringFormat("%ds", (int)(TimeCurrent() - feed.lastTickTime))
                                       : "never";
                PrintFormat("[ENTRY-GATE] entry held mid-cycle | reason=symbol_feed | %s state=%d tickAge=%s",
                            symbol, feed.state, ageText);
            }
            continue;
        }

        // Batch 280: the same incident, one step earlier. A symbol whose market is shut or whose
        // broker supplies no quote still had consensus run for it and still reached the sender, where
        // every attempt ended as `[EXECUTION-BLOCKED] ... reason=market_unavailable` - measured 280
        // such lines in one 7-hour test window, all for the same symbols, each preceded by a full
        // strategy round. An entry that cannot be priced is not a signal; hold the row here.
        MqlTick quoteCheck;
        if(!SymbolInfoTick(symbol, quoteCheck) ||
           (quoteCheck.bid <= 0.0 && quoteCheck.ask <= 0.0))
        {
            CIntentTrace::LogStage(newBarSignals[i].intentId, symbol, "ENTRY_GATE", "REJECT", "quote_unavailable");
            static datetime s_lastNoQuoteLog = 0;
            if(TimeCurrent() - s_lastNoQuoteLog >= 300)
            {
                s_lastNoQuoteLog = TimeCurrent();
                PrintFormat("[ENTRY-GATE] entry held mid-cycle | reason=no_quote | %s | no bid/ask, any order would block as market_unavailable",
                            symbol);
            }
            continue;
        }

        // Batch 286: per-symbol loss-streak hold. The measured 7-day window lost 244 of its 299 dollars inside
        // losing runs of 2+ closes on a single instrument, and no risk rule knew that - each entry was sized
        // normally and the series was never seen as a series. One manager per symbol, so the streak is already
        // symbol-scoped; this is the reader, and it is off unless InpSymbolLossStreakLimit > 0.
        if(manager.IsSymbolStreakBlocked())
        {
            CIntentTrace::LogStage(newBarSignals[i].intentId, symbol, "ENTRY_GATE", "REJECT", "symbol_loss_streak_hold");
            static datetime s_lastStreakHoldLog = 0;
            if(TimeCurrent() - s_lastStreakHoldLog >= 60)
            {
                s_lastStreakHoldLog = TimeCurrent();
                PrintFormat("[ENTRY-GATE] entry held mid-cycle | reason=symbol_loss_streak | %s | %d losing closes, held %d min",
                            symbol, manager.GetSymbolLossStreak(), manager.GetSymbolLossStreakCooldownSec() / 60);
            }
            continue;
        }

        // Batch 278: the volatility model now grades risk instead of only blocking entries.
        // Batch 277 held every row at p <= 0.25, which is a veto that teaches the book
        // nothing - this EA has taken zero orders for thirteen batches, and a model allowed
        // only to subtract entries keeps it at zero. The bands (one source, two readers):
        //   p <= 0.15  -> veto (extreme compression)
        //   p <= 0.25  -> half risk, entry allowed (CandidateBuilder applies the 0.5)
        //   otherwise  -> unchanged
        // -1.0 (no model / stale) vetoes nothing.
        const double volScale = VolReg_RiskScale(symbol);
        if(volScale == 0.0)
        {
            CIntentTrace::LogStage(newBarSignals[i].intentId, symbol, "ENTRY_GATE", "REJECT", "extreme_volatility_compression");
            static datetime s_lastVolHoldLog = 0;
            if(TimeCurrent() - s_lastVolHoldLog >= 60)
            {
                s_lastVolHoldLog = TimeCurrent();
                PrintFormat("[VOL-GATE] entry held | reason=extreme_compression | %s p(expansion)=%.3f <= %.2f",
                            symbol, VolReg_Probability(symbol), VOLREG_COMPRESSION_VETO);
            }
            continue;
        }

        STradeCandidate candidate;
        bool candidateBuilt = false;

        // SPostConsensusValidation lives in PostConsensusValidator.mqh: the old nested name
        // shadowed the unrelated SValidationResult in Core/Utils/Enums.mqh.
        SPostConsensusValidation validation = manager.ValidateSignal(
                symbol, newBarSignals[i].signal, newBarSignals[i].confidence,
                newBarSignals[i].confluence, EVAL_MODE_NEW_BAR, newBarSignals[i].decisionContext,
                ++m_scanCycleSequence, cycleCorrId);

        CIntentTrace::LogStage(newBarSignals[i].intentId, symbol, "POST_CONSENSUS",
                               validation.passed ? "ACCEPT" : "REJECT",
                               validation.passed ? "validated" :
                               ((validation.vetoReason == "") ? "validator_rejected" : validation.vetoReason));

        if(!validation.passed)
        {
            m_heartbeat.IncValidatorRejects();
            continue;
        }
        m_heartbeat.IncSignalsValidated();

        // Batch 287: sizing, not holding. A symbol in a losing run keeps its entry and its slot; its risk fraction
        // shrinks instead, so the book composition stays constant and the effect on mean/stdev is separable from
        // the effect on which trades happen. 1.0 (the default) changes nothing.
        const double symbolStreakScale = manager.GetSymbolStreakRiskScale(m_config.symbolStreakRiskMinCount,
                                                                          m_config.symbolStreakRiskScale);

                if(!m_candidateBuilder.BuildCandidate(symbol, newBarSignals[i].signal, newBarSignals[i].confidence,
                newBarSignals[i].confluence, newBarSignals[i].decisionContext,
                manager, m_scanCycleSequence, candidate, m_config.useStrategyStops, cycleCorrId, symbolStreakScale,
                newBarSignals[i].intentId))
        {
            CIntentTrace::LogStage(newBarSignals[i].intentId, symbol, "CANDIDATE_BUILD", "REJECT",
                                   candidate.failureReason == "" ? "unspecified_candidate_rejection" : candidate.failureReason);
                continue;
        }
        CIntentTrace::LogStage(candidate.intentId, symbol, "CANDIDATE_BUILD", "ACCEPT",
                               StringFormat("risk_pct=%.3f lot=%.4f reservation=%s",
                                            candidate.riskPercent, candidate.lotSize,
                                            candidate.virtualReservationOwnerTag));
        candidateBuilt = true;
        candidatesBuilt++;

        CLiveAuthorityResolver::SAuthorityResult authority;
        int strategyIndices[];
        manager.GetLastSignalContributorIndices(strategyIndices);
        m_liveAuthority.SetStrategyManager(manager);
        m_liveAuthority.SetStandaloneConfidenceFloor(m_candidateBuilder.EffectiveStandaloneConfidenceFloor(symbol));
        m_liveAuthority.Resolve(
        symbol, candidate.hasAIContributor, candidate.hasONNXContributor,
        candidate.hasIndicatorContributor, candidate.indicatorContributorCount,
        candidate.confluence, candidate.confidence, candidate.qualityScore,
        candidate.convictionScore, candidate.readinessScore, candidate.contextScore,
        candidate.costScore, candidate.contributorSummary, strategyIndices,
        authority, cycleCorrId);

        candidate.liveAuthorityReason = authority.reason;

        if(!authority.allowed)
        {
            CIntentTrace::LogStage(candidate.intentId, symbol, "LIVE_AUTHORITY", "REJECT",
                                   authority.reason == "" ? "authority_denied" : authority.reason);
            m_unifiedRiskManager.ReleaseVirtualPosition(candidate.virtualReservationOwnerTag);
            continue;
        }
        CIntentTrace::LogStage(candidate.intentId, symbol, "LIVE_AUTHORITY", "ACCEPT",
                               authority.reason == "" ? "authorized" : authority.reason);

        // this multiplier sets the shipped lot. It is shrink-only, and a lot that drops under the
        // broker minimum is refused loudly rather than rounded back up, so no normalization undoes the gate.
        if(!m_candidateBuilder.ScaleLotByLiveAuthority(candidate, authority.riskMultiplier, cycleCorrId))
        {
            CIntentTrace::LogStage(candidate.intentId, symbol, "LIVE_AUTHORITY_SIZING", "REJECT",
                                   "scaled_lot_not_tradeable");
            continue;
        }


                // Reserve the neural-net observation this send will be labelled against, and put the
                // id in the order comment so the trade is traceable to the prediction that made it.
                string nnPredictionId = "";
                if(candidate.hasNeuralNetContributor)
                    ReserveNeuralNetPrediction(symbol, newBarSignals[i].signal, nnPredictionId);
                candidate.predictionId = nnPredictionId;
                bool nnLabelBound = false;

                // Only a real send arms the min-seconds-between-trades cooldown.
                CIntentTrace::LogStage(candidate.intentId, symbol, "EXECUTION", "SUBMITTED",
                                       StringFormat("requested_lot=%.4f", candidate.lotSize));
                CTradeExecutor::SExecutionResult execResult = m_tradeExecutor.Execute(candidate, cycleCorrId);
                CIntentTrace::LogStage(candidate.intentId, symbol, "EXECUTION",
                                       execResult.executed ? "ACCEPTED" : "REJECTED",
                                       execResult.executed ? "trade_manager_accepted" :
                                       ((execResult.reason == "") ? "execution_failed" : execResult.reason));
                if(execResult.executed)
                {
                    // Only a fill consumes the cycle budget: a refused or deduped send creates no exposure.
                    sendsThisCycle++;
                    m_lastTradeTime = TimeCurrent();
                    m_heartbeat.IncSignalsSent();
                    // Book executed risk into the daily entry budget: RegisterExecutedTradeRisk is
                    // the only writer of realized per-trade risk.
                    SValidationResult executedRisk;
                    executedRisk.riskPercent = candidate.riskPercent;
                    double fillRatio = (candidate.lotSize > 0.0 && execResult.filledVolume > 0.0)
                                       ? MathMin(1.0, execResult.filledVolume / candidate.lotSize) : 1.0;
                    m_unifiedRiskManager.RegisterExecutedTradeRisk(executedRisk, fillRatio);

                    // Key the closed-trade feedback to the fill this send actually got: the AI rows
                    // feed RecordOutcome (PROVEN_AI), every row feeds per-strategy attribution.
                    if(execResult.dealTicket > 0 && HistoryDealSelect(execResult.dealTicket))
                    {
                        long provPosId = HistoryDealGetInteger(execResult.dealTicket, DEAL_POSITION_ID);
                        if(provPosId > 0)
                        {
                            m_attributionManager.UpsertIntentPositionMap((ulong)provPosId, candidate.intentId);
                            CIntentTrace::LogStage(candidate.intentId, symbol, "POSITION_LINK", "BOUND",
                                                   StringFormat("position_id=%I64d", provPosId));
                            RecordExecutedTradeProvenance((ulong)provPosId, i,
                                                          candidate.contributorSummary, strategyIndices);
                            if(m_enterpriseManagers[i] != NULL)
                                m_enterpriseManagers[i].AttributeExecutedPosition((ulong)provPosId, strategyIndices);

                            if(nnPredictionId != "")
                            {
                                m_attributionManager.UpsertPredictionPositionMap((ulong)provPosId, nnPredictionId);
                                nnLabelBound = true;
                                PrintFormat("[NN-LABEL] %s | position=%I64u | prediction=%s | bound at send",
                                            symbol, (ulong)provPosId, nnPredictionId);
                            }
                        }
                    }
                }
                else if(nnPredictionId != "")
                    ReleaseNeuralNetPrediction(symbol, nnPredictionId);

                if(nnPredictionId != "" && !nnLabelBound && execResult.executed)
                    ReleaseNeuralNetPrediction(symbol, nnPredictionId);

            }
    
        // One measured cycle: feed the heartbeat accumulator so [SCAN-COST] reports a real average
        // rather than leaving the number inside the per-cycle perf-metric lines.
        ulong cycleElapsedUs = GetMicrosecondCount() - startTotal;
        m_heartbeat.IncScanCost(cycleElapsedUs);
        CJsonLogger::LogPerformance("EAOrchestrator", "GenerateAndProcessSignals_Total_us", (double)cycleElapsedUs, cycleCorrId);
}

int GetEAPositionCount() const
{
    int count = 0;
    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        ulong ticket = PositionGetTicket(i);
        if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
        if(m_tradeManager.IsEAOwnedMagic(PositionGetInteger(POSITION_MAGIC))) count++;
    }
    return count;
}

// Delegates to COrchestratorProfitGuard's static helper.

// AI cleanup helper: called on init failure and from Shutdown().
void CleanupAISubsystems()
{
    if(m_aiEngine != NULL)
    {
        delete m_aiEngine;
        m_aiEngine = NULL;
    }
    m_aiEngineReady = false;

    // No Shutdown() method on m_aiNextGenBrain: its destructor handles cleanup.
    m_aiBrainReady = false;

    // No Shutdown() method on m_aiFeedback: its destructor handles cleanup.
    m_aiFeedbackReady = false;

    Print("[CLEANUP] AI subsystems cleaned up");
}

// AI subsystem initialization. Ownership hierarchy:
// - Neural Network strategies (created via factory) are OWNED by their adapters, which are
//   registered with and OWNED by EnterpriseStrategyManager per symbol
// - CAIEngine (adaptation engine) is OWNED by CEAOrchestrator (this class)
// - m_aiNextGenBrain and m_aiFeedback are stack-allocated members of CEAOrchestrator
bool InitializeAISubsystems()
{
    if(!m_config.enableAIMode)
    {
        Print("[AI] AI mode disabled - skipping AI subsystem initialization");
        return true;
    }

    bool allSuccess = true;

    if(!m_aiNextGenBrain.Initialize(Symbol(), Period()))
    {
        Print("[INIT] WARNING: NextGen AI Brain failed to initialize");
        m_aiBrainReady = false;
        allSuccess = false;
    }
else
{
    m_aiBrainReady = true;
    Print("[AI] Runtime AI voters are adapter-owned and registered per symbol");
}

if(!m_aiFeedback.Initialize(1000))
{
    Print("[WARNING] AIPerformanceFeedback failed to initialize");
    m_aiFeedbackReady = false;
    allSuccess = false;
}
else
{
    m_aiFeedbackReady = true;
    Print("[INIT] AIPerformanceFeedback initialized for AI model adaptation");
}

// AI strategy adapters: created via factory, registered with EnterpriseStrategyManager (which owns them).
if(m_config.enableAIMode && (m_config.enableNeuralNetwork || m_config.enableTransformer ||
   m_config.enableEnsemble || m_config.enableOnnxAI || m_config.enablePythonBridgeAI))
{
    ReleaseNeuralNetStrategies();
    // One catalog pass per symbol; the per-row m_config.enableX gates live in IsCatalogAIRowEnabled().
    int aiAdapterInitCount = 0;
    for(int i = 0; i < m_managerCount; i++)
    {
        string symbol = m_enterpriseManagerSymbols[i];
        ENUM_TIMEFRAMES timeframe = (ENUM_TIMEFRAMES)Period();

        aiAdapterInitCount += RegisterCatalogAIStrategiesForSymbol(symbol, timeframe);
    }
    PrintFormat("[AI-MODE] Catalog AI adapters initialized: %d across %d manager(s)",
                aiAdapterInitCount, m_managerCount);
}

// AI Engine for adaptation (orchestrator-owned): adapts strategy weights from AI predictions.
if(ArraySize(m_enterpriseManagers) > 0)
{
    if(m_aiEngine == NULL) m_aiEngine = new CAIEngine();

    SAIAdaptiveConfig aiConfig;
    aiConfig.enabled = true;
    aiConfig.adaptationInterval = 1;
    aiConfig.useExternalLLM = m_config.enableExternalLLM;

    CEnterpriseStrategyManager* managers[];
    string symbols[];
    int managerCount = ArraySize(m_enterpriseManagers);
    ArrayResize(managers, managerCount);
    ArrayResize(symbols, managerCount);
    for(int i = 0; i < managerCount; i++)
    {
        managers[i] = m_enterpriseManagers[i];
        symbols[i] = m_enterpriseManagerSymbols[i];
    }

    if(m_aiEngine != NULL && m_aiEngine.Initialize(managers, symbols, managerCount, aiConfig))
    {
        m_aiEngineReady = true;
        if(m_config.enableExternalLLM)
        m_aiEngine.SetExternalAIEndpoint(m_config.externalLLMEndpoint);
        Print("[INIT] AI Engine initialized in ADAPTIVE mode (multi-manager)");
    }
else
{
    if(m_aiEngine != NULL)
    {
        delete m_aiEngine;
        m_aiEngine = NULL;
    }
    m_aiEngineReady = false;
    Print("[INIT] WARNING: Failed to initialize AI Engine - adaptation disabled");
    allSuccess = false;
}
}

Print("[AI-DASHBOARD] AI Health Monitoring initialized");
return allSuccess;
}

bool GetSystemInitialized() const { return m_systemInitialized; }

CTradeManager* GetTradeManager() { return GetPointer(m_tradeManager); }

// Rebuilds the shared risk reservation of every unresolved journaled intent after a restart.
// Call after ReplayAsyncTradeRequests() and before the timer starts. false means ownership is
// incomplete, so the entry point must not start trading.
bool RestoreAsyncRiskReservations()
{
    if(!m_systemInitialized || !m_unifiedRiskManager.IsInitialized())
        return false;

    SAsyncTradeRequest requests[];
    bool replayComplete = false;
    int requestCount = m_tradeManager.GetAsyncRecoverySnapshot(requests, replayComplete);
    if(requestCount < 0 || !replayComplete)
    {
        Print("[ASYNC-RECOVERY] Snapshot or replay incomplete; new entries remain blocked");
        return false;
    }

    int asyncScalpCount = 0;
    for(int i = 0; i < requestCount; i++)
    {
        if(requests[i].executionSource == ASYNC_EXEC_ASYNC)
            asyncScalpCount++;
        else if(requests[i].executionSource != ASYNC_EXEC_SYNC ||
                requests[i].reservationOwnerTag == "" || !requests[i].durableOwnership)
        {
            PrintFormat("[ASYNC-RECOVERY] Refusing invalid synchronous ownership | request=%s",
                        requests[i].requestId);
            return false;
        }
    }
    if(asyncScalpCount > 0 && !m_scalpEngine.IsInitialized())
    {
        Print("[ASYNC-RECOVERY] Unresolved fast-scalp intents require an initialized scalp engine");
        return false;
    }

    const long expectedMagic = (long)m_config.magicNumber + MAGIC_ENGINE_FAST_SCALP;
    for(int i = 0; i < requestCount; i++)
    {
        bool fastScalpRequest = requests[i].executionSource == ASYNC_EXEC_ASYNC;
        string reservationOwner = fastScalpRequest ? requests[i].idempotencyKey
                                                   : requests[i].reservationOwnerTag;
        if(requests[i].idempotencyKey == "" || reservationOwner == "" || requests[i].symbol == "" ||
           (requests[i].orderType != ORDER_TYPE_BUY && requests[i].orderType != ORDER_TYPE_SELL) ||
           (fastScalpRequest && (long)requests[i].magic != expectedMagic) ||
           !(requests[i].lot > 0.0) || !MathIsValidNumber(requests[i].lot) ||
           !(requests[i].price > 0.0) || !MathIsValidNumber(requests[i].price) ||
           !(requests[i].sl > 0.0) || !MathIsValidNumber(requests[i].sl) ||
           (fastScalpRequest && !(requests[i].tp > 0.0)) ||
           !(requests[i].tp >= 0.0) || !MathIsValidNumber(requests[i].tp) ||
           !(requests[i].riskReservedPct > 0.0) || !MathIsValidNumber(requests[i].riskReservedPct))
        {
            PrintFormat("[ASYNC-RECOVERY] Refusing incomplete or unsupported request | request=%s | magic=%I64u",
                        requests[i].requestId, requests[i].magic);
            return false;
        }

        STradeValidationRequest request;
        request.symbol          = requests[i].symbol;
        request.orderType       = requests[i].orderType;
        request.lotSize         = requests[i].lot;
        request.stopLossPips    = 0.0;
        request.takeProfitPips  = 0.0;
        request.strategy        = fastScalpRequest ? "FastScalp" : "Synchronous";
        request.strategyRole    = fastScalpRequest ? "PRIMARY_ALPHA" : "UNKNOWN";
        request.strategyCluster = fastScalpRequest ? "TREND_CLUSTER" : "UNKNOWN";
        request.clusterCode     = fastScalpRequest ? "T" : "UNKNOWN";
        request.requestTime     = requests[i].submitTime;

        if(!m_unifiedRiskManager.RestoreVirtualPosition(reservationOwner,
                                                         request,
                                                         requests[i].riskReservedPct))
        {
            PrintFormat("[ASYNC-RECOVERY] Failed to restore shared reservation | request=%s",
                        requests[i].requestId);
            return false;
        }
    }

    if(asyncScalpCount > 0)
        m_scalpEngine.RestoreAsyncRiskReservationsNow();

    PrintFormat("[ASYNC-RECOVERY] Restored %d shared risk reservation(s)", requestCount);
    return true;
}

// Call after signal generation so per-symbol [AI-VOTE] heartbeat activity is tracked.
void UpdateAIVoteActivity()
{
    if(!m_config.enableAIMode)
        return;
    
    for(int i = 0; i < m_managerCount; i++)
    {
        string symbol = m_enterpriseManagerSymbols[i];
        
        if(m_config.enableNeuralNetwork)
            m_diagnosticsManager.UpdateAIVoteActivity(symbol, "NeuralNet");
        if(m_config.enableTransformer)
            m_diagnosticsManager.UpdateAIVoteActivity(symbol, "Transformer");
        if(m_config.enableEnsemble)
            m_diagnosticsManager.UpdateAIVoteActivity(symbol, "Ensemble");
        if(m_config.enableOnnxAI)
            m_diagnosticsManager.UpdateAIVoteActivity(symbol, "ONNX");
    }
}
};

#endif // CORE_ORCHESTRATION_EA_ORCHESTRATOR_MQH


