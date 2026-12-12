import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
PIPELINE_PATH = ROOT / "Core" / "Risk" / "RiskValidationPipeline.mqh"
MARGIN_HEALTH_PATH = ROOT / "Core" / "Risk" / "RiskMarginHealth.mqh"
GRID_EXECUTION_PATH = ROOT / "Core" / "Scalp" / "GridRecoveryExecution.mqh"
GRID_ENGINE_PATH = ROOT / "Core" / "Scalp" / "GridRecoveryEngine.mqh"
ATR_SCALP_ENTRY_PATH = ROOT / "Core" / "Scalp" / "ATRScalpEntry.mqh"
SPIKE_HUNTER_EXECUTOR_PATH = ROOT / "Core" / "Scalp" / "SpikeHunterExecutor.mqh"
TRADE_MANAGER_PATH = ROOT / "Core" / "Trading" / "TradeManager.mqh"
TRADE_EXECUTOR_PATH = ROOT / "Core" / "Orchestration" / "TradeExecutor.mqh"
POSITION_SIZER_PATH = ROOT / "Core" / "Risk" / "PositionSizer.mqh"
STRATEGY_BASE_PATH = ROOT / "Core" / "Strategy" / "StrategyBase.mqh"
MOMENTUM_PATH = ROOT / "Strategies" / "SimpleMomentumStrategy.mqh"
CANDIDATE_BUILDER_PATH = ROOT / "Core" / "Orchestration" / "CandidateBuilder.mqh"
UNIFIED_RISK_PATH = ROOT / "Core" / "Risk" / "UnifiedRiskManager.mqh"
FAST_SCALP_ENTRY_PATH = ROOT / "Core" / "Scalp" / "FastScalpEntry.mqh"
FAST_SCALP_SIZING_PATH = ROOT / "Core" / "Scalp" / "FastScalpSizing.mqh"
FAST_SCALP_ENGINE_PATH = ROOT / "Core" / "Scalp" / "FastScalpEngine.mqh"
FAST_SCALP_ASYNC_PATH = ROOT / "Core" / "Scalp" / "FastScalpAsyncTracker.mqh"
FAST_SCALP_TYPES_PATH = ROOT / "Core" / "Scalp" / "FastScalpTypes.mqh"
ASYNC_EXECUTOR_PATH = ROOT / "Core" / "Trading" / "TradeMgrAsyncExecutor.mqh"
TRADE_TYPES_PATH = ROOT / "Core" / "Trading" / "TradeTypes.mqh"
POSITION_STATE_STORE_PATH = ROOT / "Core" / "Position" / "PositionMgrStateStore.mqh"
POSITION_MANAGER_PATH = ROOT / "Core" / "Position" / "PositionManager.mqh"
ATTRIBUTION_MANAGER_PATH = ROOT / "Core" / "Trading" / "TradeAttributionManager.mqh"
ORCHESTRATOR_PATH = ROOT / "Core" / "Orchestration" / "EAOrchestrator.mqh"
POST_CONSENSUS_PATH = ROOT / "Core" / "Management" / "PostConsensusValidator.mqh"
MATH_ENGINE_HUB_PATH = ROOT / "Core" / "Orchestration" / "OrchestratorMathEngineHub.mqh"
SIGNAL_CONTEXT_PATH = ROOT / "Core" / "Management" / "EntStrategySignalContext.mqh"
STATE_REPORTER_PATH = ROOT / "Core" / "Management" / "StrategyStateReporter.mqh"
DIAG_HEARTBEAT_PATH = ROOT / "Core" / "Management" / "DiagMgrHeartbeat.mqh"
LOG_MACROS_PATH = ROOT / "Core" / "Utils" / "LogMacros.mqh"
VIRTUAL_POSITION_PATH = ROOT / "Core" / "Risk" / "VirtualPosition.mqh"
COMPOUNDING_TIER_PATH = ROOT / "Core" / "Risk" / "CompoundingTierManager.mqh"
AUTONOMOUS_EA_PATH = ROOT / "MultiStrategyAutonomousEA.mq5"
TESTING_EA_PATH = ROOT / "MultiStrategyTestingEA.mq5"


def function_body(source: str, signature: str) -> str:
    start = source.index(signature)
    opening = source.index("{", start)
    depth = 0
    for position in range(opening, len(source)):
        if source[position] == "{":
            depth += 1
        elif source[position] == "}":
            depth -= 1
            if depth == 0:
                return source[opening + 1 : position]
    raise AssertionError(f"Unclosed function body: {signature}")


class RiskMarginCheckContractTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.pipeline = PIPELINE_PATH.read_text(encoding="utf-8")
        cls.margin_health = MARGIN_HEALTH_PATH.read_text(encoding="utf-8")
        cls.grid_execution = GRID_EXECUTION_PATH.read_text(encoding="utf-8")
        cls.grid_engine = GRID_ENGINE_PATH.read_text(encoding="utf-8")
        cls.atr_scalp_entry = ATR_SCALP_ENTRY_PATH.read_text(encoding="utf-8")
        cls.spike_hunter = SPIKE_HUNTER_EXECUTOR_PATH.read_text(encoding="utf-8")
        cls.trade_manager = TRADE_MANAGER_PATH.read_text(encoding="utf-8")
        cls.trade_executor = TRADE_EXECUTOR_PATH.read_text(encoding="utf-8")
        cls.position_sizer = POSITION_SIZER_PATH.read_text(encoding="utf-8")
        cls.strategy_base = STRATEGY_BASE_PATH.read_bytes().decode("cp1252")
        cls.momentum = MOMENTUM_PATH.read_text(encoding="utf-8")
        cls.candidate_builder = CANDIDATE_BUILDER_PATH.read_text(encoding="utf-8")
        cls.unified_risk = UNIFIED_RISK_PATH.read_text(encoding="utf-8")
        cls.compounding_tier = COMPOUNDING_TIER_PATH.read_text(encoding="utf-8")
        cls.fast_scalp_entry = FAST_SCALP_ENTRY_PATH.read_text(encoding="utf-8")
        cls.fast_scalp_sizing = FAST_SCALP_SIZING_PATH.read_text(encoding="utf-8")
        cls.fast_scalp_engine = FAST_SCALP_ENGINE_PATH.read_text(encoding="utf-8")
        cls.fast_scalp_async = FAST_SCALP_ASYNC_PATH.read_text(encoding="utf-8")
        cls.fast_scalp_types = FAST_SCALP_TYPES_PATH.read_text(encoding="utf-8")
        cls.async_executor = ASYNC_EXECUTOR_PATH.read_text(encoding="utf-8")
        cls.trade_types = TRADE_TYPES_PATH.read_text(encoding="utf-8")
        cls.position_state_store = POSITION_STATE_STORE_PATH.read_text(encoding="utf-8")
        cls.position_manager = POSITION_MANAGER_PATH.read_text(encoding="utf-8")
        cls.attribution_manager = ATTRIBUTION_MANAGER_PATH.read_text(encoding="utf-8")
        cls.orchestrator = ORCHESTRATOR_PATH.read_text(encoding="utf-8")
        cls.post_consensus = POST_CONSENSUS_PATH.read_text(encoding="utf-8")
        cls.math_engine_hub = MATH_ENGINE_HUB_PATH.read_text(encoding="utf-8")
        cls.signal_context = SIGNAL_CONTEXT_PATH.read_text(encoding="utf-8")
        cls.state_reporter = STATE_REPORTER_PATH.read_text(encoding="utf-8")
        cls.diag_heartbeat = DIAG_HEARTBEAT_PATH.read_text(encoding="utf-8")
        cls.log_macros = LOG_MACROS_PATH.read_text(encoding="utf-8")
        cls.virtual_position = VIRTUAL_POSITION_PATH.read_text(encoding="utf-8")
        cls.autonomous_ea = AUTONOMOUS_EA_PATH.read_text(encoding="utf-8")
        cls.testing_ea = TESTING_EA_PATH.read_text(encoding="utf-8")
        cls.signal_generator = (
            ROOT / "Core" / "Orchestration" / "SignalGenerator.mqh"
        ).read_text(encoding="utf-8")
        cls.enterprise_manager = (
            ROOT / "Core" / "Management" / "EnterpriseStrategyManager.mqh"
        ).read_text(encoding="utf-8")
        cls.diagnostics_manager = (
            ROOT / "Core" / "Management" / "DiagnosticsManager.mqh"
        ).read_text(encoding="utf-8")
        cls.microstructure_body = function_body(
            cls.math_engine_hub, "void FeedMicrostructure("
        )
        cls.timer_body = function_body(cls.orchestrator, "void OnTimer(")
        cls.tick_body = function_body(cls.orchestrator, "void OnTick(")
        cls.spread_body = function_body(
            cls.post_consensus,
            "bool CPostConsensusValidator::CheckHardSpreadCutoff(",
        )
        cls.exogenous_body = function_body(
            cls.post_consensus,
            "bool CPostConsensusValidator::CheckExogenousFilters(",
        )
        cls.ofi_body = function_body(
            cls.post_consensus,
            "bool CPostConsensusValidator::CheckOFIConfirmation(",
        )
        cls.vpin_body = function_body(
            cls.post_consensus,
            "bool CPostConsensusValidator::CheckVPINFilter(",
        )
        cls.stops_body = function_body(
            cls.candidate_builder,
            "bool CalculateStops(",
        )
        cls.execution_cost_body = function_body(
            cls.candidate_builder,
            "bool CheckExecutionCost(",
        )
        cls.validation_body = function_body(
            cls.pipeline,
            "bool CRiskValidationPipeline::ValidateMarginRequirements(",
        )
        cls.run_body = function_body(
            cls.pipeline,
            "SValidationResult CRiskValidationPipeline::Run(",
        )
        cls.risk_limits_body = function_body(
            cls.pipeline,
            "bool CRiskValidationPipeline::ValidateRiskLimits(",
        )
        cls.margin_health_body = function_body(
            cls.margin_health,
            "bool CheckFreeMarginAndLevel(",
        )
        cls.capacity_body = function_body(
            cls.candidate_builder,
            "bool CheckAccountCapacity(",
        )
        cls.daily_cap_body = function_body(
            cls.position_sizer,
            "double CPositionSizer::CapLotForDailyBudget(",
        )
        cls.risk_sized_body = function_body(
            cls.position_sizer,
            "double CPositionSizer::CalculatePositionSizeWithRisk(",
        )
        cls.risk_per_lot_body = function_body(
            cls.position_sizer,
            "double CPositionSizer::CalculateRiskPerLot(",
        )
        cls.compounding_heartbeat_body = function_body(
            cls.compounding_tier, "string GetHeartbeatString("
        )
        cls.module_heartbeats_body = function_body(
            cls.diag_heartbeat,
            "static void EmitModuleHeartbeats(",
        )
        cls.trade_risk_body = function_body(
            cls.unified_risk,
            "double CUnifiedRiskManager::CalculateTradeRisk(",
        )
        cls.strategy_risk_body = function_body(
            cls.strategy_base,
            "bool CStrategyBase::ValidateWithRiskManager(",
        )
        validator_start = cls.orchestrator.index("double validatorHardSpreadCutoff")
        validator_end = cls.orchestrator.index("PrintFormat(\"[ENTERPRISE-CONFIG]", validator_start)
        cls.validator_config = cls.orchestrator[validator_start:validator_end]
        cls.effective_risk_body = function_body(
            cls.unified_risk,
            "double CUnifiedRiskManager::GetEffectiveRiskPerTrade(",
        )
        cls.execute_market_body = function_body(
            cls.trade_manager,
            "bool CTradeManager::ExecuteMarketOrder(",
        )
        cls.trade_execute_body = function_body(
            cls.trade_executor,
            "SExecutionResult Execute(",
        )
        cls.pending_body = function_body(
            cls.trade_executor,
            "void CheckPendingConfirmations(",
        )
        cls.queue_body = function_body(
            cls.trade_executor,
            "void QueueConfirmation(",
        )
        cls.scalp_risk_body = function_body(
            cls.fast_scalp_entry,
            "static bool ValidateRiskAndAdjust(",
        )
        cls.scalp_sizing_body = function_body(
            cls.fast_scalp_sizing,
            "static double ResolveBaseLotSize(",
        )
        cls.grid_open_body = function_body(
            cls.grid_engine,
            "bool OpenGridLevel(",
        )
        cls.scalp_execute_body = function_body(
            cls.fast_scalp_entry,
            "static bool Execute(",
        )
        cls.async_submit_body = function_body(
            cls.async_executor,
            "bool SubmitAsync(",
        )
        cls.async_transaction_body = function_body(
            cls.async_executor,
            "void ProcessTradeTransaction(",
        )
        cls.async_timeout_body = function_body(
            cls.async_executor,
            "void CheckAsyncTimeouts(",
        )
        cls.closed_training_body = function_body(
            cls.orchestrator,
            "void ProcessClosedPositionsForNNTraining(",
        )
        cls.manager_transactions_body = function_body(
            cls.orchestrator,
            "void ProcessManagerTradeTransactions(",
        )

    def test_broker_order_check_uses_candidate_market_request(self):
        for expression in (
            "marginRequest.action = TRADE_ACTION_DEAL",
            "marginRequest.volume = request.lotSize",
            "marginRequest.type = request.orderType",
            "marginRequest.type_filling = fillingMode",
            "OrderCheck(marginRequest, marginCheck)",
        ):
            with self.subTest(expression=expression):
                self.assertIn(expression, self.validation_body)

    def test_missing_quotes_and_failed_broker_checks_reject(self):
        self.assertIn("SymbolInfoTick(request.symbol, currentTick)", self.validation_body)
        self.assertIn("!MathIsValidNumber(currentTick.bid) || !MathIsValidNumber(currentTick.ask)", self.validation_body)
        self.assertIn("currentTick.bid <= 0.0 || currentTick.ask <= 0.0", self.validation_body)
        self.assertIn("!orderCheckPassed || marginCheck.retcode != 0", self.validation_body)
        self.assertIn("!MathIsValidNumber(marginCheck.margin_free)", self.validation_body)
        self.assertIn("marginCheck.margin <= 0.0", self.validation_body)
        self.assertIn("marginCheck.margin_level <= 0.0", self.validation_body)

    def test_netting_projection_is_not_manually_approximated(self):
        self.assertNotIn("OrderCalcMargin(", self.validation_body)
        self.assertNotIn("PositionsTotal()", self.validation_body)
        self.assertIn("marginCheck.margin_free", self.validation_body)
        self.assertIn("marginCheck.margin_level", self.validation_body)

    def test_positive_volume_requires_measured_margin_and_level(self):
        self.assertIn("marginCheck.margin <= 0.0", self.validation_body)
        self.assertIn("marginCheck.margin_level <= 0.0", self.validation_body)

    def test_margin_health_rejects_unmeasured_projection(self):
        self.assertIn("projectedMarginLevel <= 0.0", self.margin_health_body)

    def test_candidate_capacity_fails_closed_when_margin_is_unavailable(self):
        self.assertNotIn("marginRequired = candidate.entryPrice", self.capacity_body)
        self.assertNotIn("marginRequired = candidate.entryPrice * minLot", self.capacity_body)
        self.assertIn("return false;", self.capacity_body)

    def test_market_readiness_gates_fail_closed(self):
        self.assertIn("!MathIsValidNumber(point) || point <= 0.0", self.spread_body)
        self.assertIn("!MathIsValidNumber(bid) || !MathIsValidNumber(ask)", self.spread_body)
        self.assertIn("bid <= 0.0 || ask <= 0.0 || ask <= bid", self.spread_body)
        self.assertNotIn("point = 0.00001", self.spread_body)
        self.assertNotIn("(ask - bid) : 0.0", self.spread_body)

        self.assertIn("!atrReady || !atrLongReady", self.exogenous_body)
        self.assertIn("atrValue <= 1e-9 || atrLongValue <= 1e-9", self.exogenous_body)
        self.assertIn("return false;", self.exogenous_body)
        self.assertNotIn("Missing ATR never vetoes", self.exogenous_body)

        self.assertIn("if(ofiEngine == NULL)", self.ofi_body)
        self.assertIn('reason = "ofi_unavailable";', self.ofi_body)
        self.assertIn("if(!ofiEngine.IsWarmedUp())", self.ofi_body)
        self.assertIn('reason = "ofi_not_ready";', self.ofi_body)
        self.assertIn("return false;", self.ofi_body)
        self.assertIn("if(vpinFilter == NULL || !vpinFilter.IsWarmedUp())", self.vpin_body)
        self.assertIn('reason = "vpin_unavailable";', self.vpin_body)

    def test_candidate_stop_and_cost_measurements_cannot_fall_back(self):
        self.assertIn("!MathIsValidNumber(point) || point <= 0.0", self.stops_body)
        self.assertIn("return false;", self.stops_body)
        self.assertIn("!(atrValue > 0.0) || !MathIsValidNumber(atrValue)", self.stops_body)
        self.assertNotIn("fallbackByStopLevel", self.stops_body)
        self.assertNotIn("fallbackByPrice", self.stops_body)
        self.assertNotIn("if(point <= 0) return true;", self.execution_cost_body)
        self.assertNotIn("tick.ask <= tick.bid) return true;", self.execution_cost_body)

    def test_daily_budget_cap_fails_closed_when_margin_is_unavailable(self):
        self.assertIn("return 0.0;", self.daily_cap_body)
        self.assertIn("marginPerLot <= 0.0", self.daily_cap_body)

    def test_family_override_cannot_exceed_active_risk(self):
        self.assertIn("m_adaptiveTuner.GetActiveRiskPerTradePercent()", self.effective_risk_body)
        self.assertIn("MathMin(m_riskOverrides[i].riskPerTradePercent", self.effective_risk_body)

    def test_risk_sizing_caps_after_modifiers_and_rechecks_broker_rounding(self):
        self.assertIn("if(!MathIsValidNumber(riskPercent) || riskPercent <= 0.0)", self.risk_sized_body)
        self.assertIn("return 0.0;", self.risk_sized_body)
        self.assertNotIn("riskPercent = m_params.riskPercent;", self.risk_sized_body)
        self.assertIn("CalculateRiskPerLot(symbol, stopLossPips)", self.risk_sized_body)
        self.assertIn("GetRiskDenominator()", self.risk_sized_body)
        self.assertIn("maxLotByRisk", self.risk_sized_body)
        self.assertIn("NormalizeVolume(symbol, maxLotByRisk)", self.risk_sized_body)
        self.assertIn("ValidatePositionSize(symbol, size, stopLossPips)", self.risk_sized_body)
        self.assertIn("finalRiskPct > riskPercent", self.risk_sized_body)
        cap_index = self.risk_sized_body.index("maxLotByRisk")
        validate_index = self.risk_sized_body.index("ValidatePositionSize(symbol, size, stopLossPips)")
        final_check_index = self.risk_sized_body.index("finalRiskPct > riskPercent")
        self.assertLess(cap_index, validate_index)
        self.assertLess(validate_index, final_check_index)

    def test_position_sizer_uses_broker_stop_profit_and_requires_quotes(self):
        self.assertIn("SymbolInfoDouble(symbolParam, SYMBOL_VOLUME_MIN)", self.risk_per_lot_body)
        self.assertIn("SymbolInfoDouble(symbolParam, SYMBOL_ASK)", self.risk_per_lot_body)
        self.assertIn("SymbolInfoDouble(symbolParam, SYMBOL_BID)", self.risk_per_lot_body)
        self.assertIn("ask <= 0.0 || bid <= 0.0", self.risk_per_lot_body)
        self.assertIn("OrderCalcProfit(ORDER_TYPE_BUY", self.risk_per_lot_body)
        self.assertIn("OrderCalcProfit(ORDER_TYPE_SELL", self.risk_per_lot_body)
        self.assertIn("bool buyMeasured = OrderCalcProfit(", self.risk_per_lot_body)
        self.assertIn("bool sellMeasured = OrderCalcProfit(", self.risk_per_lot_body)
        self.assertIn("!buyMeasured || !sellMeasured", self.risk_per_lot_body)
        self.assertIn("return -1.0;", self.risk_per_lot_body)
        self.assertNotIn("SYMBOL_TRADE_TICK_VALUE", self.risk_per_lot_body)

    def test_compounding_heartbeat_reports_effective_operator_envelope(self):
        self.assertIn("effectiveRiskPercent", self.compounding_heartbeat_body)
        self.assertIn("effectiveMaxDrawdownPercent", self.compounding_heartbeat_body)
        self.assertIn("effective_risk=%.2f%%", self.compounding_heartbeat_body)
        self.assertIn("effective_maxdd=%.2f%%", self.compounding_heartbeat_body)
        self.assertIn("tier_risk=%.1f%%", self.compounding_heartbeat_body)
        self.assertIn("tier_maxdd=%.1f%%", self.compounding_heartbeat_body)
        self.assertNotIn("| risk=%.1f%%", self.compounding_heartbeat_body)
        self.assertNotIn("| maxdd=%.1f%%", self.compounding_heartbeat_body)
        self.assertIn(
            "compoundingTierManager.GetHeartbeatString("
            "riskManager.GetActiveRiskPerTradePercent(),",
            self.module_heartbeats_body,
        )
        self.assertIn(
            'riskManager.GetEffectiveMaxDrawdown("")',
            self.module_heartbeats_body,
        )
        self.assertIn(
            "EmitModuleHeartbeats(m_compoundingTierManager,",
            self.diagnostics_manager,
        )
        self.assertIn(
            "m_skewStepAnalyzer, m_familyWeightMatrix,",
            self.diagnostics_manager,
        )
        self.assertIn("m_riskManager, corrId);", self.diagnostics_manager)

    def test_module_heartbeat_owns_its_risk_manager_dependency(self):
        self.assertIn("CUnifiedRiskManager* riskManager", self.diag_heartbeat)
        self.assertIn("if(riskManager == NULL)", self.module_heartbeats_body)
        self.assertNotIn("m_riskManager", self.module_heartbeats_body)

    def test_unified_risk_measurement_rejects_unpriced_stop_loss(self):
        self.assertIn("SymbolInfoDouble(symbolParam, SYMBOL_ASK)", self.trade_risk_body)
        self.assertIn("SymbolInfoDouble(symbolParam, SYMBOL_BID)", self.trade_risk_body)
        self.assertIn(
            "!MathIsValidNumber(ask) || !MathIsValidNumber(bid)",
            self.trade_risk_body,
        )
        self.assertIn("ask <= 0.0 || bid <= 0.0", self.trade_risk_body)
        self.assertIn("bool buyMeasured = OrderCalcProfit(", self.trade_risk_body)
        self.assertIn("bool sellMeasured = OrderCalcProfit(", self.trade_risk_body)
        self.assertIn("!buyMeasured || !sellMeasured", self.trade_risk_body)
        self.assertIn("return -1.0;", self.trade_risk_body)
        self.assertNotIn("SYMBOL_TRADE_TICK_VALUE", self.trade_risk_body)
        self.assertNotIn("SYMBOL_TRADE_TICK_SIZE", self.trade_risk_body)

    def test_direct_strategy_sizing_failure_and_missing_risk_manager_fail_closed(self):
        self.assertNotIn("calculatedLot = SymbolInfoDouble(m_symbol, SYMBOL_VOLUME_MIN)", self.momentum)
        self.assertIn('return RejectSignal("MOMENTUM_SIZING_FAILED");', self.momentum)
        missing_manager = self.strategy_risk_body.index("if(riskMgr == NULL)")
        self.assertIn("return false;", self.strategy_risk_body[missing_manager:missing_manager + 120])
        self.assertNotIn("allow trade", self.strategy_risk_body)
        self.assertIn("GetEffectiveRiskPerTrade(request.symbol)", self.strategy_risk_body)
        self.assertIn("STradeValidationRequest sizedRequest = request;", self.strategy_risk_body)
        self.assertIn("cappedLot < brokerMinLot", self.strategy_risk_body)
        self.assertIn("ValidateTradeRequest(sizedRequest, tagPrefix, \"\", false)", self.strategy_risk_body)
        self.assertLess(
            self.strategy_risk_body.index("cappedLot = NormalizeDouble"),
            self.strategy_risk_body.index("ValidateTradeRequest(sizedRequest"),
        )

    def test_scalp_and_grid_sizing_fail_closed_without_measured_lot(self):
        self.assertIn("return 0.0;", self.scalp_sizing_body)
        self.assertIn("CalculatePositionSizeWithRisk", self.scalp_sizing_body)
        self.assertNotIn("SYMBOL_VOLUME_MIN", self.scalp_sizing_body)
        self.assertNotIn("MIN_LOT_SIZE", self.scalp_sizing_body)
        self.assertIn("CalculatePositionSizeWithRisk", self.grid_open_body)
        self.assertNotIn("baseLot = (minLot > 0.0)", self.grid_open_body)
        self.assertNotIn("baseLot = 0.01", self.grid_open_body)
        self.assertIn("if(baseLot <= 0.0)", self.grid_open_body)
        refused = self.grid_open_body.index("Risk sizing unavailable")
        self.assertIn("return false;", self.grid_open_body[refused:refused + 160])

    def test_shared_risk_gate_enforces_symbol_effective_limit(self):
        self.assertIn(
            "double maxRiskPerTrade = m_host.GetEffectiveRiskPerTrade(request.symbol);",
            self.risk_limits_body,
        )
        self.assertIn("!MathIsValidNumber(maxRiskPerTrade)", self.risk_limits_body)
        self.assertIn("riskPercent > maxRiskPerTrade", self.risk_limits_body)
        self.assertNotIn("riskPercent > m_config.maxRiskPerTradePercent", self.risk_limits_body)

    def test_scalp_sizes_to_effective_trade_limit_not_aggregate_budget(self):
        self.assertIn("double perTradeRiskPct", self.fast_scalp_sizing)
        self.assertIn("perTradeRiskPct, confidence);", self.scalp_sizing_body)
        self.assertNotIn("config.scalpRiskPct, confidence", self.scalp_sizing_body)
        should_enter = function_body(self.fast_scalp_engine, "bool ShouldEnterScalp(")
        self.assertIn(
            "double candidateRiskPct = m_riskManager.GetEffectiveRiskPerTrade(symbol);",
            should_enter,
        )
        self.assertIn(
            "ResolveBaseLotSize(symbol, cfg, confidence, candidateRiskPct, m_positionSizer)",
            should_enter,
        )

    def test_synthetic_symbols_do_not_enable_unsupported_volume_vetoes(self):
        self.assertIn(
            "const bool volumeEnginesAllowed =\n        !COrchestratorSymbolClassifier::IsSyntheticIndexSymbolName(symbol);",
            self.validator_config,
        )
        self.assertIn("m_config.enableOFIProxy && volumeEnginesAllowed", self.validator_config)
        self.assertIn("m_config.enableVPINFilter && volumeEnginesAllowed", self.validator_config)
        self.assertIn("if(ofiEngine == NULL)", self.ofi_body)
        self.assertIn("if(vpinFilter == NULL || !vpinFilter.IsWarmedUp())", self.vpin_body)

    def test_configured_symbol_validation_preserves_family_delimiters(self):
        self.assertNotIn('StringReplace(tempSymbols, " ", "");', self.autonomous_ea)
        self.assertNotIn('StringReplace(temp, " ", "");', self.autonomous_ea)
        self.assertGreaterEqual(self.autonomous_ea.count("StringTrimLeft(sym);"), 2)
        self.assertGreaterEqual(self.autonomous_ea.count("StringTrimRight(sym);"), 2)
        self.assertIn("if(IsSyntheticIndexSymbolName(sym))", self.autonomous_ea)

    def test_final_execution_revalidates_repriced_risk_and_margin(self):
        normalize_index = self.execute_market_body.index("NormalizeAndValidateStops(")
        final_gate_index = self.execute_market_body.index("ValidateFinalExecution(")
        send_index = self.execute_market_body.index("symbolTrade.Buy(")

        self.assertLess(normalize_index, final_gate_index)
        self.assertLess(final_gate_index, send_index)
        self.assertIn("approvedRiskPercent", self.execute_market_body)
        self.assertIn("OrderCheck(", self.trade_manager)
        self.assertIn("marginCheck.margin <= 0.0", self.trade_manager)
        self.assertIn("actualRiskPercent > approvedRiskPercent", self.trade_manager)

    def test_lot_fit_only_shrinks_one_step_and_still_passes_the_final_gate(self):
        shared_inputs = (ROOT / "Core" / "Config" / "SharedEAInputs.mqh").read_text(encoding="utf-8")
        self.assertIn("input bool     InpFitLotToApprovedRisk = true;", shared_inputs)

        fit = function_body(self.trade_manager, "double FitVolumeToApprovedRisk(")
        self.assertIn("NormalizeDouble(volume - step, 8)", fit)
        self.assertIn("reduced < minVolume - 1e-9", fit)
        self.assertNotIn("volume + step", fit)

        execute = self.execute_market_body
        self.assertIn("ValidateFinalExecution(symbolName, orderType, sendVolume", execute)
        self.assertIn("stopLoss, takeProfit, approvedRiskPercent, finalExecutionReason)", execute)
        self.assertIn("PrepareSynchronous(orderType, symbolName, sendVolume", execute)
        self.assertLess(
            execute.index("FitVolumeToApprovedRisk("),
            execute.index("ValidateFinalExecution("),
        )

        send = self.trade_execute_body
        arm = send.index("SetFitLotToApprovedRisk(m_fitLotToApprovedRisk)")
        opened = send.index("m_tradeManager.OpenPosition(")
        disarm = send.index("SetFitLotToApprovedRisk(false)")
        self.assertLess(arm, opened)
        self.assertLess(opened, disarm)
        for source in (self.grid_execution, self.atr_scalp_entry, self.spike_hunter, self.fast_scalp_entry):
            self.assertNotIn("SetFitLotToApprovedRisk", source)

    def test_entry_rule_defaults_match_the_measured_choice(self):
        shared_inputs = (ROOT / "Core" / "Config" / "SharedEAInputs.mqh").read_text(encoding="utf-8")
        for name in ("InpBreakerFirstRetestOnly", "InpCandleThreeBarOnly"):
            self.assertRegex(shared_inputs, rf"input bool\s+{name} = true;")
        for name in (
            "InpOrbFirstBreakOnly",
            "InpTurtleOneShotSweep",
            "InpSrWithTrendOncePerBar",
            "InpLiqSweepInsideOpen",
            "InpCompressionRevised",
        ):
            self.assertRegex(shared_inputs, rf"input bool\s+{name} = false;")

    def test_margin_health_uses_broker_projected_level(self):
        self.assertIn("const double projectedMarginLevel", self.margin_health)
        self.assertIn("projectedFreeMargin < minimumProjectedFreeMargin", self.margin_health_body)
        self.assertIn("projectedMarginLevel < m_minMarginLevel", self.margin_health_body)
        self.assertNotIn("equity / projectedMargin", self.margin_health_body)

    def test_cold_start_budget_uses_only_ea_owned_positions(self):
        count_start = self.pipeline.index("int openPositionCount = 0;")
        count_end = self.pipeline.index("bool isColdStart", count_start)
        count_logic = self.pipeline[count_start:count_end]
        self.assertIn("IsMagicOwned(PositionGetInteger(POSITION_MAGIC))", count_logic)
        self.assertNotIn("int openPositionCount = PositionsTotal()", count_logic)

    def test_grid_recovery_uses_shared_execution_for_entry_and_close(self):
        entry_body = function_body(
            self.grid_execution,
            "bool ExecuteEntry(",
        )
        close_body = function_body(
            self.grid_execution,
            "bool ClosePositionTicket(",
        )

        self.assertIn("if(m_tradeManager == NULL)", entry_body)
        self.assertIn("m_tradeManager.OpenPosition(", entry_body)
        self.assertIn("m_tradeManager.GetLastExecutionReceipt(receipt)", entry_body)
        self.assertIn("if(m_tradeManager == NULL)", close_body)
        self.assertIn("m_tradeManager.ClosePosition(ticket", close_body)
        self.assertNotIn("CTrade ", entry_body)
        self.assertNotIn("CTrade ", close_body)
        self.assertIn("GetDynamicSlippage(symbolName)", self.trade_manager)
        self.assertNotIn("SetDeviationInPoints(50)", self.grid_execution)

    def test_close_requires_position_reconciliation_before_release(self):
        close_body = function_body(self.trade_manager, "bool CTradeManager::ClosePosition(")
        request_index = close_body.index("symbolTrade.PositionClose(ticket)")
        verify_index = close_body.index("if(PositionSelectByTicket(ticket))", request_index)
        release_index = close_body.index("RemoveEAOwnedPosition(ticket)")

        self.assertLess(request_index, verify_index)
        self.assertLess(verify_index, release_index)
        self.assertIn("GetDynamicSlippage(localSymbol)", close_body)
        self.assertIn("m_lastTradeResult = closeResult", close_body)

    def test_pending_confirmation_retains_reservation_until_resolved(self):
        self.assertNotIn("reservationReleased", self.trade_executor)
        self.assertNotIn("ReleaseVirtualPosition(", self.pending_body)
        self.assertNotIn("RemovePendingAt(i);", self.pending_body)
        self.assertIn("ownership retained pending broker reconciliation", self.pending_body)

    def test_confirmation_queue_full_rejects_instead_of_evicting_ownership(self):
        self.assertNotIn("RemovePendingAt(0);", self.queue_body)
        self.assertIn("m_pendingCount >= m_maxPending", self.trade_execute_body)
        self.assertIn("ReleaseVirtualPosition(candidate.virtualReservationOwnerTag)", self.trade_execute_body)

    def test_candidate_lot_is_step_valid_before_final_risk_gate(self):
        source = (ROOT / 'Core' / 'Orchestration' / 'CandidateBuilder.mqh').read_text(encoding='utf-8')
        body = function_body(source, 'bool BuildCandidate(')
        self.assertIn('SYMBOL_VOLUME_MIN', body)
        self.assertIn('SYMBOL_VOLUME_MAX', body)
        self.assertIn('SYMBOL_VOLUME_STEP', body)
        self.assertIn('MathIsValidNumber(volumeStep) && volumeStep > 0.0', body)
        self.assertIn('brokerMaxLot >= brokerMinLot', body)
        normalize = body.index('CTradeMgrPricing::NormalizeVolume(symbol, lotSize)')
        risk = body.index('CalculateTradeRisk(symbol, candidate.lotSize')
        request = body.index('tradeReq.lotSize = candidate.lotSize')
        final_gate = body.index('ValidateTradeRequest(tradeReq, ' + chr(34) + 'final-lot' + chr(34))
        self.assertLess(normalize, risk)
        self.assertLess(risk, request)
        self.assertLess(request, final_gate)
        self.assertIn('if(normalizedLot < lotSize)', body)
        self.assertIn('lotSize = normalizedLot;', body)
        self.assertIn('normalizedLot > lotSize', body)

    def test_grid_close_failure_retains_ownership_and_blocks_new_levels(self):
        close_all = function_body(self.grid_engine, "bool CloseAllGrids(")
        manage = function_body(self.grid_engine, "void ManageGridPositions(")
        failed_close = close_all.index("if(!m_execution.ClosePositionTicket(")
        failed_close_continue = close_all.index("continue;", failed_close)
        state_clear = close_all.index("m_symbolStates[idx].levels[l].isActive = false;", failed_close)
        aggregate_clear = close_all.index("m_symbolStates[idx].activeLevelCount = 0;")

        self.assertLess(failed_close_continue, state_clear)
        self.assertLess(close_all.index("if(allClosed)", failed_close), aggregate_clear)
        self.assertIn("ownership and risk state retained", close_all)
        self.assertIn("blocking additional entries until the position ticket resolves", manage)
        self.assertNotIn("GetLastTicket()", self.grid_execution)
    def test_fast_scalp_preserves_exact_approved_risk_and_owner(self):
        self.assertIn("SValidationResult &riskResult", self.fast_scalp_entry)
        self.assertIn("riskResult = result;", self.scalp_risk_body)
        self.assertIn("SValidationResult", self.fast_scalp_engine)
        self.assertIn("m_entryRiskResult", self.fast_scalp_engine)
        self.assertIn("riskResult.riskPercent", self.scalp_execute_body)
        self.assertIn("riskResult.virtualReservationOwnerTag", self.scalp_execute_body)
        self.assertNotIn("GetActiveRiskPerTradePercent()", self.scalp_execute_body)

    def test_fast_scalp_synchronizes_positions_once_before_entry_scan(self):
        fast_path = function_body(self.orchestrator, "void ProcessScalpFastPath(")
        self.assertNotIn("SyncScalpPositionTracking();", fast_path)
        self.assertLess(
            fast_path.index("ManageScalpPositions();"),
            fast_path.index("ShouldEnterScalp("),
        )
        exit_source = (ROOT / "Core" / "Scalp" / "FastScalpExit.mqh").read_text(encoding="utf-8")
        manage = function_body(exit_source, "static void ManageScalpPositions(")
        self.assertLess(
            manage.index("SyncScalpPositionTracking(tracker, expectedMagic);"),
            manage.index("for(int i = tracker.Count() - 1;"),
        )
        should_enter = function_body(self.fast_scalp_engine, "bool ShouldEnterScalp(")
        self.assertNotIn("SyncScalpPositionTracking();", should_enter)

    def test_fast_scalp_rejects_cheap_entry_holds_before_portfolio_risk_work(self):
        should_enter = function_body(self.fast_scalp_engine, "bool ShouldEnterScalp(")
        restore = should_enter.index("RestoreAsyncRiskReservations();")
        rebuild = should_enter.index("m_riskBudget.Rebuild(")
        self.assertIn("CooldownElapsed(", should_enter)
        self.assertLess(should_enter.index("CooldownElapsed("), restore)
        self.assertLess(should_enter.index("LastEntryTime(symbol)"), restore)
        self.assertLess(should_enter.index("CountScalpPositionsOnSymbol(symbol)"), restore)
        self.assertLess(should_enter.index("CountScalpPositionsOnSymbol(symbol)"), rebuild)
        entry_gates = function_body(self.fast_scalp_entry, "static bool PassesEntryGates(")
        self.assertIn("CooldownElapsed(config, lastScalpTime)", entry_gates)

    def test_fast_scalp_releases_owner_when_candidate_never_reaches_send(self):
        should_enter = function_body(self.fast_scalp_engine, "bool ShouldEnterScalp(")
        self.assertIn("ValidateRiskAndAdjust(", should_enter)
        self.assertIn("m_entryRiskResult", should_enter)
        self.assertIn("FinalizeLotSize(symbol, lotSize)", should_enter)
        self.assertIn("ReleaseVirtualPosition(m_entryRiskResult.virtualReservationOwnerTag)", should_enter)
        self.assertIn("m_entryRiskResult = SValidationResult();", self.fast_scalp_engine)

    def test_scalp_releases_only_reservations_proven_not_submitted(self):
        execute = self.scalp_execute_body
        self.assertIn("HasAsyncReservationOwner(reservationOwnerTag)", execute)
        async_failure = execute[execute.index("if(!sent)"):execute.index("// Batch 152")]
        self.assertIn("if(!tradeManager.WasLastSubmissionAttempted() &&", async_failure)
        self.assertIn("!tradeManager.HasAsyncReservationOwner(reservationOwnerTag))", async_failure)
        self.assertIn("ReleaseVirtualPosition(reservationOwnerTag)", async_failure)
        sync_failure = execute[execute.index("tradeManager.GetLastExecutionReceipt(receipt);"):execute.index("if(result)")]
        self.assertIn("if(result || tradeManager.HasAsyncReservationOwner(reservationOwnerTag) ||", sync_failure)
        self.assertIn("!tradeManager.WasLastSubmissionAttempted())", sync_failure)
        self.assertIn('riskResult.virtualReservationOwnerTag = "";', sync_failure)
        self.assertIn("ReleaseVirtualPosition(reservationOwnerTag)", sync_failure)
        self.assertEqual(execute.count("ReleaseVirtualPosition(reservationOwnerTag)"), 6)
        engine_execute = function_body(self.fast_scalp_engine, "bool ExecuteScalpTrade(")
        submitted = engine_execute[engine_execute.index("bool sent = CFastScalpEntry::Execute("):]
        self.assertNotIn("ReleaseVirtualPosition(", submitted)

    def test_all_reservation_callers_release_only_proven_pre_send_failures(self):
        open_position = function_body(self.trade_manager, "bool CTradeManager::OpenPosition(")
        self.assertLess(
            open_position.index("m_lastSubmissionAttempted = false;"),
            open_position.index("ResetExecutionReceipt(symbol, normalizedVolume)"),
        )
        executor = function_body(self.trade_executor, "SExecutionResult Execute(")
        self.assertIn("!m_tradeManager.WasLastSubmissionAttempted()", executor)
        self.assertIn("!m_tradeManager.HasAsyncReservationOwner(candidate.virtualReservationOwnerTag)", executor)
        for source in (self.grid_execution, self.atr_scalp_entry, self.spike_hunter):
            submitted = source[source.index("m_tradeManager.OpenPosition("):]
            self.assertIn("!m_tradeManager.WasLastSubmissionAttempted()", submitted)
            self.assertIn("!m_tradeManager.HasAsyncReservationOwner(riskResult.virtualReservationOwnerTag)", submitted)
            self.assertNotIn("receipt.submitTime == 0", submitted)

    def test_trade_manager_exposes_the_actual_submission_boundary(self):
        execute = function_body(self.trade_manager, "bool CTradeManager::ExecuteMarketOrder(")
        open_position = function_body(self.trade_manager, "bool CTradeManager::OpenPosition(")
        send_async = function_body(self.trade_manager, "bool CTradeManager::SendTradeAsync(")
        self.assertIn("bool WasLastSubmissionAttempted() const", self.trade_manager)
        self.assertIn("m_lastSubmissionAttempted = false;", open_position)
        self.assertIn("m_lastSubmissionAttempted = false;", execute)
        self.assertLess(
            execute.index("m_lastSubmissionAttempted = false;"),
            execute.index("while(retryCount < MAX_TRADE_RETRIES"),
        )
        self.assertLess(
            execute.index("PrepareSynchronous(orderType"),
            execute.index("m_lastSubmissionAttempted = true;"),
        )
        self.assertLess(
            execute.index("m_lastSubmissionAttempted = true;"),
            execute.index("symbolTrade.Buy(sendVolume"),
        )
        self.assertIn("bool submissionAttempted = false;", send_async)
        self.assertLess(
            send_async.index("ValidateFinalExecution(symbol"),
            send_async.index("m_asyncExecutor.SubmitAsync("),
        )
        self.assertIn("riskReservedPct, idempotencyKey, submissionAttempted", send_async)
        self.assertIn("m_lastSubmissionAttempted = submissionAttempted;", send_async)
        submit = function_body(self.async_executor, "bool SubmitAsync(")
        self.assertIn("bool &submissionAttempted", self.async_executor)
        self.assertIn("submissionAttempted = false;", submit)
        self.assertLess(
            submit.index("PersistAsyncTradeRequest(m_pendingAsyncTrades[idx])"),
            submit.index("submissionAttempted = true;"),
        )
        self.assertLess(
            submit.index("submissionAttempted = true;"),
            submit.index("OrderSendAsync(request, result)"),
        )
        owner_query = function_body(self.async_executor, "bool HasAsyncReservationOwner(")
        self.assertIn("m_pendingAsyncTrades[i].reservationOwnerTag == ownerTag", owner_query)
        self.assertIn("m_quarantineTrades[i].reservationOwnerTag == ownerTag", owner_query)

    def test_fast_scalp_never_releases_uncertain_synchronous_ownership(self):
        submitted = self.scalp_execute_body[self.scalp_execute_body.index("//--- Synchronous mode:"):]
        self.assertNotIn("if(!result)\n", submitted)
        self.assertIn("if(!result && !tradeManager.WasLastSubmissionAttempted() &&", submitted)
        self.assertIn("!tradeManager.HasAsyncReservationOwner(reservationOwnerTag))", submitted)
        self.assertEqual(self.scalp_execute_body.count("ReleaseVirtualPosition(reservationOwnerTag)"), 6)

    def test_fast_scalp_tracker_cannot_release_or_cancel_durable_orders(self):
        self.assertNotIn("ReleaseVirtualPosition(", self.fast_scalp_async)
        self.assertNotIn("CancelLiveOrder(", self.fast_scalp_async)
        self.assertNotIn("TRADE_ACTION_REMOVE", self.fast_scalp_async)
        self.assertNotIn("ReleaseReservation(", self.fast_scalp_async)
        engine_execute = function_body(self.fast_scalp_engine, "bool ExecuteScalpTrade(")
        submitted = engine_execute[engine_execute.index("bool sent = CFastScalpEntry::Execute("):]
        self.assertNotIn("ReleaseVirtualPosition(", submitted)
    def test_async_runtime_reconciliation_survives_journal_failure(self):
        send_guards = function_body(self.async_executor, "bool CheckSendGuards(")
        self.assertIn("if(!m_asyncReplayComplete)", send_guards)
        self.assertNotIn("if(!m_asyncReplayComplete)", self.async_transaction_body)
        self.assertNotIn("if(!m_asyncReplayComplete)", self.async_timeout_body)

    def test_async_failed_send_tombstone_is_retained_until_durable(self):
        failure_start = self.async_submit_body.index("if(!submissionAccepted && !submissionUncertain)")
        failure_end = self.async_submit_body.index("return false;", failure_start)
        failure_branch = self.async_submit_body[failure_start:failure_end]
        persist_index = failure_branch.index("PersistLifecycle(")
        remove_index = failure_branch.index("RemovePendingAt(idx);")
        self.assertLess(persist_index, remove_index)
        self.assertIn("if(!PersistLifecycle(", failure_branch)
        self.assertIn("else\n            {", failure_branch)

    def test_async_uncertain_submission_remains_tracked(self):
        self.assertIn("TRADE_RETCODE_TIMEOUT", self.async_submit_body)
        self.assertIn("TRADE_RETCODE_CONNECTION", self.async_submit_body)
        self.assertIn("submissionUncertain", self.async_submit_body)

    def test_async_submission_requires_caller_stable_idempotency_key(self):
        self.assertIn(
            "const string idempotencyKey",
            self.trade_manager,
        )
        self.assertIn("const string idempotencyKey", self.async_executor)
        self.assertIn('if(idempotencyKey == "")', self.async_submit_body)
        self.assertLess(
            self.async_submit_body.index("IsDuplicateIdempotencyKey(idempotencyKey)"),
            self.async_submit_body.index("ArrayResize(m_pendingAsyncTrades, newSize)"),
        )
        self.assertNotIn("string idempotencyKey = requestId;", self.async_submit_body)
        self.assertIn(
            "magic, 5000, riskPerTrade, reservationOwnerTag",
            self.scalp_execute_body,
        )

    def test_invalid_risk_does_not_consume_async_idempotency_key(self):
        self.assertLess(
            self.async_submit_body.index("MissingOrInvalidRiskReservation"),
            self.async_submit_body.index("RememberIdempotencyKey(idempotencyKey)"),
        )

    def test_anonymous_async_intent_retains_owner_until_unique_broker_match(self):
        self.assertIn("FindUniqueAsyncOrderTicket(", self.trade_types)
        resolver = function_body(
            self.trade_types,
            "ulong FindUniqueAsyncOrderTicket(",
        )
        self.assertIn("anonymousIntentCount > 1", resolver)
        self.assertIn("candidateCount > 1", resolver)
        self.assertIn("ORDER_MAGIC", resolver)
        self.assertIn("ORDER_SYMBOL", resolver)
        self.assertIn("ORDER_TYPE", resolver)
        self.assertIn("ORDER_VOLUME_INITIAL", resolver)
        self.assertIn("ORDER_SL", resolver)
        self.assertIn("ORDER_TP", resolver)
        self.assertIn("excludedTickets", resolver)
        self.assertIn("point * 1e-6", resolver)
        executor_intent = function_body(
            self.async_executor,
            "static bool SameAnonymousIntent(",
        )
        tracker_intent = function_body(
            self.fast_scalp_async,
            "static bool SameAnonymousIntent(",
        )
        self.assertIn("point * 1e-6", executor_intent)
        self.assertIn("point * 1e-6", tracker_intent)

        tracked = function_body(
            self.fast_scalp_async,
            "bool OnAsyncOrderSent(",
        )
        self.assertIn("orderTicket == 0 && reservationOwnerTag == \"\"", tracked)
        self.assertIn("m_pendingAsync[i].reservationOwnerTag == reservationOwnerTag", tracked)
        pending_check = function_body(
            self.fast_scalp_async,
            "void CheckPendingAsyncOrders(",
        )
        self.assertIn("ResolveAnonymousTicket(m_pendingAsync[i])", pending_check)
        self.assertLess(
            pending_check.index("ResolveAnonymousTicket(m_pendingAsync[i])"),
            pending_check.index("MoveToReservedLedger(m_pendingAsync[i])"),
        )
        ledger_check = function_body(
            self.fast_scalp_async,
            "void RecheckReservedLedger(",
        )
        self.assertIn("ResolveAnonymousTicket(m_reservedLedger[i])", ledger_check)
        self.assertNotIn("ReleaseReservation(", pending_check)
        self.assertNotIn("CancelLiveOrder(", pending_check)
        self.assertNotIn("ReleaseReservation(", ledger_check)

        scalp_restore = function_body(
            self.fast_scalp_engine,
            "void RestoreAsyncRiskReservations(",
        )
        self.assertNotIn("requests[i].ticket == 0 ||", scalp_restore)

        settle = function_body(
            self.async_executor,
            "bool SettleExpiredRequest(",
        )
        self.assertIn("ResolveMissingTicket(m_pendingAsyncTrades[i])", settle)
        self.assertLess(
            settle.index("ResolveMissingTicket(m_pendingAsyncTrades[i])"),
            settle.index("HistoryOrderSelect(ticket)"),
        )
        quarantine = function_body(
            self.async_executor,
            "void CheckQuarantineReconciliation(",
        )
        self.assertIn("ResolveMissingTicket(m_quarantineTrades[i])", quarantine)

    def test_async_orders_carry_a_bounded_stable_broker_lineage(self):
        lineage = function_body(self.trade_types, "string BuildAsyncBrokerLineage(")
        self.assertIn('if(stableKey == "")', lineage)
        self.assertIn('StringFormat("AT:%08X%08X", first, second)', lineage)
        self.assertIn("request.comment   = BuildAsyncBrokerLineage(idempotencyKey)", self.async_submit_body)
        self.assertLess(
            self.async_submit_body.index("string requestId = BuildRequestId(magic)"),
            self.async_submit_body.index("request.comment   = BuildAsyncBrokerLineage(idempotencyKey)"),
        )
        self.assertNotIn('request.comment   = "AsyncTrade"', self.async_submit_body)
        self.assertNotIn('request.comment = "AsyncTrade"', self.fast_scalp_async)
        self.assertIn(
            "request.comment = BuildAsyncBrokerLineage(pending.reservationOwnerTag)",
            self.fast_scalp_async,
        )
        self.assertIn(
            "request.comment = BuildAsyncBrokerLineage(ledger.reservationOwnerTag)",
            self.fast_scalp_async,
        )
        tracker_intent = function_body(
            self.fast_scalp_async,
            "static bool SameAnonymousIntent(",
        )
        self.assertIn("BuildAsyncBrokerLineage(ownerTag) == request.comment", tracker_intent)
        self.assertIn('request.comment == "AsyncTrade"', tracker_intent)

    def test_anonymous_recovery_requires_exact_broker_comment(self):
        resolver = function_body(self.trade_types, "ulong FindUniqueAsyncOrderTicket(")
        self.assertIn("HistoryOrderGetString(ticket, ORDER_COMMENT) != request.comment", resolver)
        self.assertIn("OrderGetString(ORDER_COMMENT) != request.comment", resolver)

    def test_replay_remembers_terminal_idempotency_keys(self):
        self.assertIn("m_seenIdempotencyKeys[]", self.async_executor)
        replay = function_body(
            self.async_executor,
            "void ReplayAsyncTradeRequests(",
        )
        self.assertIn("!RememberIdempotencyKey(recovered.idempotencyKey)", replay)
        terminal_filter = replay.index("recovered.journalState == ASYNC_JOURNAL_FAILED")
        self.assertLess(
            replay.index("RememberIdempotencyKey(recovered.idempotencyKey)"),
            terminal_filter,
        )
        duplicate = function_body(
            self.async_executor,
            "bool IsDuplicateIdempotencyKey(",
        )
        self.assertIn("m_seenIdempotencyKeys", duplicate)

    def test_restored_async_reservations_are_shared_and_non_expiring(self):
        reserve = function_body(self.virtual_position, "bool Reserve(")
        self.assertIn("const int ttlSeconds = 60", self.virtual_position)
        self.assertIn("m_positions[size].ttlSeconds = ttlSeconds;", reserve)
        self.assertIn("virtual bool RestoreVirtualPosition(", self.unified_risk)
        self.assertIn("CUnifiedRiskManager::RestoreVirtualPosition(", self.unified_risk)
        self.assertIn("riskPercent, 0);", self.unified_risk)

        restore = function_body(
            self.orchestrator,
            "bool RestoreAsyncRiskReservations(",
        )
        self.assertIn("GetAsyncRecoverySnapshot(requests, replayComplete)", restore)
        self.assertIn("!replayComplete", restore)
        self.assertIn("MAGIC_ENGINE_FAST_SCALP", restore)
        self.assertIn("!(requests[i].price > 0.0)", restore)
        self.assertIn("!(requests[i].sl > 0.0)", restore)
        self.assertIn("fastScalpRequest && !(requests[i].tp > 0.0)", restore)
        self.assertIn("asyncScalpCount > 0 && !m_scalpEngine.IsInitialized()", restore)
        self.assertIn("m_scalpEngine.RestoreAsyncRiskReservationsNow();", restore)
        self.assertIn(
            "RestoreVirtualPosition(reservationOwner,",
            restore,
        )
        self.assertIn(
            'request.strategy        = fastScalpRequest ? "FastScalp" : "Synchronous";',
            restore,
        )
        self.assertLess(
            restore.index("reservationOwner = fastScalpRequest ?"),
            restore.index("RestoreVirtualPosition(reservationOwner,"),
        )
        self.assertLess(
            restore.index("RestoreVirtualPosition(reservationOwner,"),
            restore.index("m_scalpEngine.RestoreAsyncRiskReservationsNow();"),
        )

        scalp_restore = function_body(
            self.fast_scalp_engine,
            "void RestoreAsyncRiskReservations(",
        )
        self.assertRegex(
            scalp_restore,
            r"requests\[i\]\.submitTime,\s*requests\[i\]\.idempotencyKey",
        )

    def test_synchronous_send_requires_durable_prepared_intent(self):
        prepare = function_body(self.async_executor, "bool PrepareSynchronous(")
        self.assertIn("ASYNC_EXEC_SYNC", prepare)
        self.assertIn("reservationOwnerTag", prepare)
        self.assertIn("PersistLifecycle(m_pendingAsyncTrades[idx])", prepare)
        self.assertIn("ASYNC_JOURNAL_PREPARED", prepare)
        self.assertIn("if(!m_asyncExecutor.PrepareSynchronous(", self.execute_market_body)
        self.assertIn(
            "bool resultPersisted = m_asyncExecutor.MarkSubmissionResult(preparedKey, tradeResult, finalDefiniteFailure);",
            self.execute_market_body,
        )
        self.assertIn("if(!resultPersisted)", self.execute_market_body)
        self.assertIn("m_asyncExecutor.MarkSubmissionUncertain(preparedKey);", self.execute_market_body)
        self.assertIn("bool finalDefiniteFailure = false;", self.execute_market_body)
        self.assertIn(
            "if(!executionConfirmed && finalDefiniteFailure)",
            self.execute_market_body,
        )
        self.assertIn(
            "m_asyncExecutor.ReleaseDefiniteSynchronousFailure(reservationOwnerTag);",
            self.execute_market_body,
        )
        self.assertLess(
            self.execute_market_body.index("SetExpertMagicNumber(shipMagic)"),
            self.execute_market_body.index("PrepareSynchronous("),
        )
        self.assertLess(
            self.execute_market_body.index("if(!m_asyncExecutor.PrepareSynchronous("),
            self.execute_market_body.index("symbolTrade.Buy("),
        )
        self.assertLess(
            self.execute_market_body.index("if(!m_asyncExecutor.PrepareSynchronous("),
            self.execute_market_body.index("symbolTrade.Sell("),
        )
        self.assertNotIn("FindFreshPositionForSend(", self.execute_market_body)
        self.assertIn("IsUncertainSubmission(", self.execute_market_body)
        self.assertIn("MarkSubmissionUncertain(preparedKey)", self.execute_market_body)
        send = self.trade_execute_body[
            self.trade_execute_body.index("OpenPosition(") :
        ]
        self.assertIn("candidate.virtualReservationOwnerTag", send[: send.index(");")])

    def test_synchronous_retries_use_fresh_keys_and_keep_duplicate_guard(self):
        request_id = function_body(self.async_executor, "string BuildRequestId(")
        self.assertIn("m_requestSequence++;", request_id)
        self.assertIn("m_requestSequence);", request_id)

        prepare = function_body(self.async_executor, "bool PrepareSynchronous(")
        self.assertIn('string key = intentId + "|" + BuildRequestId(magic);', prepare)
        self.assertIn("if(!RememberIdempotencyKey(key))", prepare)
        self.assertIn("m_pendingAsyncTrades[idx].requestId = BuildRequestId(magic);", prepare)
        self.assertLess(
            prepare.index('string key = intentId + "|" + BuildRequestId(magic);'),
            prepare.index("ArrayResize(m_pendingAsyncTrades, newSize)"),
        )

        remember = function_body(self.async_executor, "bool RememberIdempotencyKey(")
        self.assertIn("IsDuplicateIdempotencyKey(key)", remember)
        duplicate = function_body(self.async_executor, "bool IsDuplicateIdempotencyKey(")
        self.assertIn("m_seenIdempotencyKeys[i] == key", duplicate)
        self.assertIn("m_pendingAsyncTrades[i].idempotencyKey == key", duplicate)
        self.assertIn("m_quarantineTrades[i].idempotencyKey == key", duplicate)

    def test_reconciliation_uses_only_broker_entry_deals(self):
        fill = function_body(self.async_executor, "bool FillVolumeFromDeals(")
        self.assertIn("DEAL_ENTRY_IN", fill)
        self.assertIn("DEAL_ENTRY_INOUT", fill)
        settle = function_body(self.async_executor, "bool SettleExpiredRequest(")
        self.assertNotIn("MathMax(m_pendingAsyncTrades[i].filledVolume", settle)
        self.assertNotIn("m_pendingAsyncTrades[i].filledValue;", settle)
        self.assertIn("double filled = historyFilled;", settle)
        self.assertIn("double filledValue = historyValue;", settle)
        quarantine = function_body(self.async_executor, "void CheckQuarantineReconciliation(")
        self.assertNotIn("!historyHasFill && m_quarantineTrades[i].filledVolume", quarantine)
        self.assertIn("FillVolumeFromDeals(", quarantine)
        self.assertNotIn("HistoryDealsTotal()", quarantine)

    def test_sync_confirmation_never_races_durable_aggregation(self):
        pending = function_body(self.trade_executor, "void CheckPendingConfirmations(")
        self.assertNotIn("HistoryDealsTotal()", pending)
        self.assertNotIn("RecordAttribution(", pending)
        self.assertIn("ResolveJournaledSynchronous();", pending)
        resolved = function_body(self.trade_executor, "void ResolveJournaledSynchronous(")
        self.assertIn("resolvedRequests[j].filledVolume", resolved)
        self.assertIn("resolvedRequests[j].filledValue", resolved)

    def test_late_position_registration_uses_the_exact_broker_deal(self):
        record = function_body(
            self.trade_executor,
            "void RecordPositionState(",
        )
        resolved = function_body(self.trade_executor, "void ResolveJournaledSynchronous(")
        self.assertIn("RecordPositionState(dealTicket, resolvedRequests[j].ticket, candidate", resolved)
        self.assertIn("HistoryDealSelect(dealTicket)", record)
        self.assertIn("HistoryDealGetString(dealTicket, DEAL_SYMBOL) != candidate.symbol", record)
        self.assertIn("(ulong)HistoryDealGetInteger(dealTicket, DEAL_ORDER) != orderTicket", record)
        self.assertIn("HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID)", record)
        self.assertNotIn("HistorySelect(", record)

    def test_terminal_sync_resolutions_release_confirmation_slots_without_fill_attribution(self):
        resolved = function_body(self.trade_executor, "void ResolveJournaledSynchronous(")
        self.assertNotIn("!(resolvedRequests[j].filledVolume > 0.0)", resolved)
        self.assertIn("bool hasBrokerFill =", resolved)
        self.assertIn("resolvedRequests[j].filledVolume > 0.0", resolved)
        self.assertIn("resolvedRequests[j].executionReceipt.dealTicket > 0", resolved)
        self.assertIn("if(!hasBrokerFill)", resolved)
        self.assertIn("RemovePendingAt(pendingIndex);", resolved)
        self.assertLess(
            resolved.index("bool hasBrokerFill ="),
            resolved.index("RecordAttribution(candidate"),
        )

    def test_async_definite_failure_release_belongs_to_executor(self):
        failure = self.async_submit_body[
            self.async_submit_body.index("if(!submissionAccepted && !submissionUncertain)"):
            self.async_submit_body.index("return false;", self.async_submit_body.index("if(!submissionAccepted && !submissionUncertain)"))
        ]
        self.assertIn("ReleaseDefiniteSynchronousFailure(idempotencyKey)", failure)
        self.assertLess(failure.index("PersistLifecycle("), failure.index("ReleaseDefiniteSynchronousFailure"))

    def test_synchronous_replay_reconciles_without_resending_or_expiring_ownership(self):
        self.assertIn("ASYNC_EXEC_SYNC", self.trade_types)
        self.assertIn("reservationOwnerTag", self.trade_types)
        self.assertIn("bool durableOwnership", self.trade_types)
        mark = function_body(self.async_executor, "bool MarkSubmissionUncertain(")
        self.assertIn("PersistLifecycle(m_pendingAsyncTrades[i])", mark)
        result = function_body(self.async_executor, "bool MarkSubmissionResult(")
        self.assertIn("definiteFailure = false;", result)
        self.assertIn("result.retcode == 0", result)
        self.assertIn("bool uncertain = result.volume > 0.0 ||", result)
        self.assertIn("result.retcode == TRADE_RETCODE_DONE ||", result)
        self.assertIn("definiteFailure = true;", result)
        self.assertIn("m_pendingAsyncTrades[i].journalState == ASYNC_JOURNAL_FAILED", result)
        self.assertNotIn("m_pendingAsyncTrades[i].filledVolume = result.volume", result)
        self.assertNotIn("m_pendingAsyncTrades[i].filledValue = result.price * result.volume", result)
        self.assertNotIn("m_pendingAsyncTrades[i].journalState = ASYNC_JOURNAL_RESOLVED", result)
        self.assertIn("FillVolumeFromDeals(", self.async_transaction_body)
        self.assertNotIn("filledVolume += trans.volume", self.async_transaction_body)
        self.assertNotIn("filledValue  += trans.price * trans.volume", self.async_transaction_body)
        release = function_body(self.async_executor, "void ReleaseDurableTerminalOwnership(")
        self.assertIn("!request.persisted", release)
        self.assertIn("request.journalState != ASYNC_JOURNAL_RESOLVED", release)
        self.assertIn("request.journalState != ASYNC_JOURNAL_FAILED", release)
        retry = function_body(self.async_executor, "void RetryPendingPersistence(")
        self.assertIn("m_pendingAsyncTrades[i].journalState == ASYNC_JOURNAL_FAILED", retry)
        self.assertIn("ReleaseDurableTerminalOwnership(m_pendingAsyncTrades[i]);", retry)
        self.assertLess(
            retry.index("ReleaseDurableTerminalOwnership(m_pendingAsyncTrades[i]);"),
            retry.index("RemovePendingAt(i);"),
        )
        self.assertIn(
            "void ReleaseDefiniteSynchronousFailure(const string reservationOwnerTag)",
            self.async_executor,
        )
        settle = function_body(self.async_executor, "bool SettleExpiredRequest(")
        self.assertIn("PersistLifecycle(m_pendingAsyncTrades[i])", settle)
        self.assertIn("ASYNC_JOURNAL_RESOLVED", settle)
        replay = function_body(self.async_executor, "void ReplayAsyncTradeRequests(")
        self.assertNotIn("OrderSendAsync(", replay)
        self.assertIn("executionSource = (ENUM_ASYNC_EXECUTION_SOURCE)sourceValue", replay)
        self.assertIn("recovered.reservationOwnerTag = reservationOwnerTag", replay)
        self.assertIn("recovered.durableOwnership = durableOwnership", replay)
        timeout = function_body(self.async_executor, "void CheckAsyncTimeouts(")
        self.assertIn("executionSource != ASYNC_EXEC_ASYNC", timeout)
        restore = function_body(self.orchestrator, "bool RestoreAsyncRiskReservations(")
        self.assertIn("ASYNC_EXEC_SYNC", restore)
        self.assertIn("requests[i].reservationOwnerTag", restore)
        self.assertIn("RestoreVirtualPosition(reservationOwner", restore)
        prune = function_body(self.virtual_position, "int PruneStale(")
        self.assertIn("!m_positions[i].durableOwnership", prune)
        coverage = function_body(self.virtual_position, "int PruneCoveredByPositions(")
        self.assertIn("if(m_positions[i].durableOwnership)", coverage)

    def test_synchronous_acceptance_requires_exact_broker_deal_aggregation(self):
        execute = function_body(self.trade_manager, "bool CTradeManager::ExecuteMarketOrder(")
        broker_receipt = function_body(
            self.async_executor,
            "bool GetSynchronousBrokerReceipt(",
        )
        self.assertIn("GetSynchronousBrokerReceipt(preparedKey, brokerReceipt)", execute)
        self.assertIn("bool brokerFillConfirmed =", execute)
        self.assertIn("executionConfirmed = brokerFillConfirmed;", execute)
        self.assertIn("m_lastExecutionReceipt.filledVolume = brokerReceipt.filledVolume;", execute)
        self.assertIn("m_lastExecutionReceipt.averagePrice = brokerReceipt.averagePrice;", execute)
        self.assertNotIn("IsSuccessfulFillRetcode(tradeResult.retcode) && tradeResult.volume > 0.0", execute)
        self.assertNotIn("m_lastExecutionReceipt.filledVolume = (tradeResult.volume", execute)
        self.assertNotIn("m_lastExecutionReceipt.averagePrice = (tradeResult.price", execute)
        self.assertIn("FillVolumeFromDeals(", broker_receipt)
        self.assertIn("HistoryOrderGetInteger(intent.ticket, ORDER_MAGIC)", broker_receipt)
        self.assertIn("HistoryOrderGetString(intent.ticket, ORDER_SYMBOL)", broker_receipt)
        self.assertIn("PersistLifecycle(intent)", broker_receipt)
        self.assertIn("if(!sendAccepted && !executionConfirmed)", execute)
        self.assertIn("if(executionConfirmed)\n            {\n                m_lastExecutionReceipt.accepted = true;", execute)
        self.assertIn(
            'if(executionConfirmed)\n                LogTradeOperation("OPEN", symbolName, orderType, m_lastExecutionReceipt.filledVolume, true, tradeDetails);',
            execute,
        )
        self.assertIn(
            "if(executionConfirmed && (stopLoss > 0.0 || takeProfit > 0.0))",
            execute,
        )

    def test_replay_accepts_each_exact_supported_row_schema_independently(self):
        replay = function_body(self.async_executor, "void ReplayAsyncTradeRequests(")
        header = function_body(
            self.async_executor,
            "static bool IsSupportedJournalHeader(",
        )
        row_width = function_body(
            self.async_executor,
            "static bool IsSupportedJournalRowWidth(",
        )
        self.assertIn("IsSupportedJournalHeader(line)", replay)
        self.assertIn("int count = StringSplit(header, ',', actualFields)", header)
        self.assertIn("count != 17 && count != 22 && count != 25", header)
        self.assertIn("StringSplit(expectedHeader, ',', expectedFields)", header)
        self.assertIn("actualFields[i] != expectedFields[i]", header)
        self.assertIn("IsSupportedJournalRowWidth(count)", replay)
        self.assertIn("return count == 17 || count == 22 || count == 25;", row_width)
        self.assertNotIn("count != journalFieldCount", replay)
        self.assertNotIn('StringFind(line, "ticket,symbol,orderType")', replay)

    def test_replay_rejects_identity_mutation_and_illegal_lifecycle_regression(self):
        replay = function_body(self.async_executor, "void ReplayAsyncTradeRequests(")
        transition = function_body(
            self.async_executor,
            "static bool JournalTransitionAllowed(",
        )
        identity = function_body(
            self.async_executor,
            "static bool JournalIdentityMatches(",
        )
        invariants = identity + transition
        self.assertIn("!JournalIdentityMatches(first, second)", transition)
        self.assertIn(
            "!JournalTransitionAllowed(latestRequests[existing], recovered)",
            replay,
        )
        for field in (
            "idempotencyKey",
            "symbol",
            "orderType",
            "lot",
            "price",
            "sl",
            "tp",
            "magic",
            "submitTime",
            "comment",
            "riskReservedPct",
            "executionSource",
            "reservationOwnerTag",
        ):
            with self.subTest(field=field):
                self.assertIn(f"first.{field} == second.{field}", invariants)
        self.assertIn("first.ticket > 0 && first.ticket != second.ticket", transition)
        self.assertIn("first.confirmed && !second.confirmed", transition)
        self.assertIn("second.filledVolume + 1e-8 < first.filledVolume", transition)
        self.assertIn("first.journalState == ASYNC_JOURNAL_RESOLVED", transition)
        self.assertIn("first.journalState == ASYNC_JOURNAL_FAILED", transition)

    def test_replay_rejects_terminal_rows_without_consistent_evidence(self):
        replay = function_body(self.async_executor, "void ReplayAsyncTradeRequests(")
        terminal = function_body(
            self.async_executor,
            "static bool HasConsistentTerminalEvidence(",
        )
        self.assertIn("HasConsistentTerminalEvidence(", replay)
        self.assertIn("confirmed && journalState != ASYNC_JOURNAL_RESOLVED", terminal)
        self.assertIn("if(ticket == 0 || !confirmed)", terminal)
        self.assertIn("filledVolume > 0.0 && expired", terminal)
        self.assertIn("filledVolume <= 0.0 && !expired", terminal)
        self.assertIn("journalState == ASYNC_JOURNAL_FAILED &&", terminal)
        self.assertIn("if(count == 17 && confirmed)", replay)
        self.assertIn("confirmed = false;", replay)
        self.assertIn("journalState = ASYNC_JOURNAL_PENDING;", replay)

    def test_legacy_resolved_rows_cannot_bypass_terminal_evidence(self):
        replay = function_body(self.async_executor, "void ReplayAsyncTradeRequests(")
        terminal = function_body(
            self.async_executor,
            "static bool HasConsistentTerminalEvidence(",
        )
        self.assertNotIn("count == 22 && journalState", replay)
        self.assertIn("if(count == 17 && confirmed)", replay)
        self.assertIn(
            "if(!HasConsistentTerminalEvidence(journalState, ticket, confirmed, expired,",
            replay,
        )
        self.assertIn("if(ticket == 0 || !confirmed)", terminal)

    def test_synchronous_broker_comment_is_bounded_before_durable_prepare(self):
        normalize = function_body(self.trade_types, "string NormalizeBrokerComment(")
        self.assertIn("const int maxCommentLength = 31;", normalize)
        self.assertIn("StringSubstr(comment, 0, maxCommentLength)", normalize)
        self.assertIn("string brokerComment = NormalizeBrokerComment(comment);", self.execute_market_body)
        self.assertIn("stopLoss, takeProfit, shipMagic, brokerComment, intentId", self.execute_market_body)
        self.assertIn(
            "symbolTrade.Buy(sendVolume, symbolName, executionPrice, stopLoss, takeProfit, brokerComment)",
            self.execute_market_body,
        )
        self.assertIn(
            "symbolTrade.Sell(sendVolume, symbolName, executionPrice, stopLoss, takeProfit, brokerComment)",
            self.execute_market_body,
        )
        self.assertLess(
            self.execute_market_body.index("string brokerComment = NormalizeBrokerComment(comment);"),
            self.execute_market_body.index("if(!m_asyncExecutor.PrepareSynchronous("),
        )

    def test_journal_replay_rejects_malformed_ownership_and_rows(self):
        replay = function_body(self.async_executor, "void ReplayAsyncTradeRequests(")
        self.assertIn("IsSupportedJournalRowWidth(count)", replay)
        self.assertIn("ParseIntegerField(fields[22], sourceValue)", replay)
        self.assertIn("ParseBooleanField(fields[24], durableOwnership)", replay)
        self.assertIn("sourceValue != ASYNC_EXEC_ASYNC && sourceValue != ASYNC_EXEC_SYNC", replay)
        self.assertNotIn("StringToInteger(fields[22])", replay)
        self.assertNotIn("StringToInteger(fields[24]) == 1", replay)
        self.assertIn("orderType != ORDER_TYPE_BUY && orderType != ORDER_TYPE_SELL", replay)

        persist = function_body(self.async_executor, "static bool PersistAsyncTradeRequest(")
        self.assertIn("IsCsvSafe(asyncTrade.symbol)", persist)
        self.assertIn("IsCsvSafe(asyncTrade.idempotencyKey)", persist)
        self.assertIn("IsCsvSafe(asyncTrade.comment)", persist)
        self.assertIn("IsCsvSafe(asyncTrade.requestId)", persist)
        self.assertIn("IsCsvSafe(asyncTrade.reservationOwnerTag)", persist)

        numeric = function_body(self.async_executor, "static bool IsNumericField(")
        self.assertIn("bool hasDigits = false;", numeric)
        self.assertIn("bool exponentValid = false;", numeric)
        self.assertIn("i == length", numeric)

    def test_late_resolution_preserves_exact_broker_deal_identity(self):
        fill = function_body(self.async_executor, "bool FillVolumeFromDeals(")
        self.assertIn("ulong &dealTicket", self.async_executor)
        self.assertIn("dealTicket = 0;", fill)
        self.assertIn("if(dealTicket == 0)", fill)
        settle = function_body(self.async_executor, "bool SettleExpiredRequest(")
        self.assertIn("ulong historyDealTicket = 0;", settle)
        self.assertIn("historyFilled, historyValue, historyDealTicket", settle)
        self.assertIn("executionReceipt.dealTicket = historyDealTicket", settle)

        quarantine = function_body(
            self.async_executor,
            "void CheckQuarantineReconciliation(",
        )
        self.assertIn("ulong historyDealTicket = 0;", quarantine)
        self.assertIn("FillVolumeFromDeals(", quarantine)
        self.assertIn("if(historyDealTicket > 0)", quarantine)
        self.assertIn(
            "m_quarantineTrades[i].executionReceipt.dealTicket = historyDealTicket",
            quarantine,
        )

        transaction = function_body(
            self.async_executor,
            "void ProcessTradeTransaction(const MqlTradeTransaction &trans,",
        )
        self.assertIn("executionReceipt.dealTicket = historyDealTicket", transaction)
        self.assertNotIn("executionReceipt.dealTicket = trans.deal", transaction)
        self.assertIn("trans.volume <= 0.0", transaction)
        self.assertIn("trans.price <= 0.0", transaction)

    def test_synchronous_resolutions_drive_exact_attribution(self):
        confirmations = function_body(self.trade_executor, "void CheckPendingConfirmations(")
        self.assertIn("ResolveJournaledSynchronous();", confirmations)
        self.assertLess(
            confirmations.index("ResolveJournaledSynchronous();"),
            confirmations.index("if(m_pendingCount <= 0) return;"),
        )
        resolved = function_body(self.trade_executor, "void ResolveJournaledSynchronous(")
        self.assertIn("m_tradeManager.ConsumeResolvedSynchronous(resolvedRequests)", resolved)
        self.assertIn("candidate.virtualReservationOwnerTag == resolvedRequests[j].reservationOwnerTag", resolved)
        self.assertIn("resolvedRequests[j].symbol", resolved)
        self.assertIn("resolvedRequests[j].orderType", resolved)
        self.assertIn("resolvedRequests[j].executionReceipt.dealTicket", resolved)
        self.assertIn("resolvedRequests[j].filledVolume", resolved)
        self.assertIn("resolvedRequests[j].filledValue", resolved)
        self.assertIn("RecordAttribution(", resolved)
        self.assertIn("RecordPositionState(", resolved)
        self.assertIn("MapToNeuralNetPrediction(", resolved)
        self.assertIn("RemovePendingAt(pendingIndex);", resolved)
        self.assertNotIn("HistoryDealsTotal()", resolved)

        execute = function_body(self.trade_executor, "SExecutionResult Execute(")
        self.assertIn("receipt.retcode == 0", execute)
        self.assertIn("receipt.retcode == TRADE_RETCODE_PLACED", execute)

        transaction = function_body(
            self.async_executor,
            "void ProcessTradeTransaction(const MqlTradeTransaction &trans,",
        )
        self.assertIn("QueueResolvedSynchronous(m_pendingAsyncTrades[i]);", transaction)
        self.assertLess(
            transaction.index("QueueResolvedSynchronous(m_pendingAsyncTrades[i]);"),
            transaction.index("ReleaseDurableTerminalOwnership(m_pendingAsyncTrades[i]);"),
        )

    def test_restart_resolution_without_candidate_is_explicitly_unattributed(self):
        resolved = function_body(self.trade_executor, "void ResolveJournaledSynchronous(")
        unmatched = resolved[
            resolved.index("if(pendingIndex < 0)"):
            resolved.index("double filledVolume", resolved.index("if(pendingIndex < 0)"))
        ]
        self.assertIn("[EXECUTION-UNATTRIBUTED]", unmatched)
        self.assertIn("resolvedRequests[j].requestId", unmatched)
        self.assertIn("resolvedRequests[j].executionReceipt.dealTicket", unmatched)
        self.assertIn("resolvedRequests[j].symbol", unmatched)
        self.assertNotIn("RecordAttribution(", unmatched)
        self.assertNotIn("RecordPositionState(", unmatched)

    def test_entry_points_require_async_ownership_restoration(self):
        for source in (self.autonomous_ea, self.testing_ea):
            with self.subTest(entry_point=source is self.autonomous_ea):
                self.assertIn("ReplayAsyncTradeRequests();", source)
                self.assertIn(
                    "if(!g_orchestrator.RestoreAsyncRiskReservations())",
                    source,
                )
                self.assertLess(
                    source.index("ReplayAsyncTradeRequests();"),
                    source.index("RestoreAsyncRiskReservations()"),
                )
                self.assertLess(
                    source.index("RestoreAsyncRiskReservations()"),
                    source.index("EventSetTimer(1);"),
                )

    def test_async_resolved_fill_waits_for_durable_tombstone(self):
        resolved_start = self.async_transaction_body.index("m_pendingAsyncTrades[i].confirmed = true;")
        resolved_end = self.async_transaction_body.index("RemovePendingAt(i);", resolved_start)
        resolved_branch = self.async_transaction_body[resolved_start:resolved_end]
        self.assertIn("PersistLifecycle(", resolved_branch)
        self.assertIn("break;", resolved_branch)

    def test_closed_position_state_is_removed_after_outcome_consumption(self):
        remove = function_body(self.position_state_store, "void RemovePositionState(")
        self.assertIn("FindPositionStateIndex(positionId)", remove)
        self.assertIn("EraseAt(idx);", remove)
        self.assertIn("m_stateStore.RemovePositionState(positionId);", self.position_manager)
        self.assertIn(
            "m_positionManager.RemovePositionState(positionId);",
            self.attribution_manager,
        )

        consume_index = self.closed_training_body.index("ConsumePendingCloseProfit(positionIds[i]);")
        prediction_index = self.closed_training_body.index("predId = predictionIds[i];")
        training_index = self.closed_training_body.index("UpdateTradeResultByPredictionId(")
        cleanup_index = self.closed_training_body.index("RemovePositionState(positionIds[i]);")
        self.assertLess(consume_index, cleanup_index)
        self.assertLess(prediction_index, cleanup_index)
        self.assertLess(training_index, cleanup_index)

    def test_partial_close_does_not_remove_position_state(self):
        self.assertIn("IsEAPositionIdOpen(positionId)", self.manager_transactions_body)
        self.assertNotIn("RemovePositionState(", self.manager_transactions_body)

    def test_microstructure_feed_uses_one_valid_fresh_tick_snapshot(self):
        body = self.microstructure_body
        self.assertEqual(body.count("SymbolInfoTick("), 1)
        self.assertIn("!SymbolInfoTick(sym, tick) ||", body)
        self.assertIn("!MathIsValidNumber(tick.bid)", body)
        self.assertIn("!MathIsValidNumber(tick.ask)", body)
        self.assertIn("!MathIsValidNumber(tick.volume)", body)
        self.assertIn("tick.bid <= 0.0 || tick.ask <= tick.bid", body)
        self.assertIn("tick.time <= 0", body)
        self.assertIn("TimeCurrent()", body)
        self.assertNotIn("SymbolInfoDouble(sym, SYMBOL_BID)", body)
        self.assertNotIn("SymbolInfoInteger(sym, SYMBOL_VOLUME)", body)

    def test_microstructure_rejects_stale_and_duplicate_snapshots_before_engines(self):
        body = self.microstructure_body
        self.assertIn("previous.tickTime == tick.time", body)
        self.assertIn("previous.tickTimeMsc == tick.time_msc", body)
        self.assertIn("previous.bid == tick.bid", body)
        self.assertIn("previous.ask == tick.ask", body)
        self.assertIn("previous.volume == tickVolume", body)
        duplicate_guard = body.index("continue;", body.index("previous.tickTime"))
        stale_guard = body.index("continue;", body.index("tick.time <= 0"))
        ofi_call = body.index("m_ofiEngines[i].OnTick(")
        self.assertLess(duplicate_guard, ofi_call)
        self.assertLess(stale_guard, ofi_call)

    def test_microstructure_has_timer_fallback_for_non_chart_symbols(self):
        self.assertIn(
            "m_mathEngineHub.FeedMicrostructure(m_mathEngineHub.GetSymbolCount());",
            self.timer_body,
        )
        self.assertIn(
            "m_mathEngineHub.FeedMicrostructure(m_mathEngineHub.GetSymbolCount());",
            self.tick_body,
        )

    def test_unused_manager_funnel_does_not_publish_constant_zeroes(self):
        self.assertNotIn("GetAggregateFunnel(", self.signal_generator)
        self.assertNotIn("GetLastCycleFunnel(", self.orchestrator)
        for source in (
            self.math_engine_hub,
            self.signal_context,
            self.state_reporter,
            self.enterprise_manager,
        ):
            self.assertNotIn("m_lastCycleSignals", source)
        self.assertNotIn("GetLastCycleSignalsGeneratedValue", self.enterprise_manager)
        self.assertNotIn("GetLastCycleSignalsAfterPipelineValue", self.enterprise_manager)
        self.assertNotIn("GetLastCycleSignalAfterQuorumValue", self.enterprise_manager)

    def test_zero_denominator_conversion_rates_are_unavailable_not_zero(self):
        ratio_body = function_body(self.diag_heartbeat, "static double Ratio(")
        self.assertIn("(denominator > 0)", ratio_body)
        self.assertIn('return "N/A";', self.diag_heartbeat)
        self.assertIn("static string RatioText(", self.diag_heartbeat)
        self.assertIn("CDiagMgrHeartbeat::RatioText(", self.diagnostics_manager)
        conversion_macro = next(
            line for line in self.log_macros.splitlines()
            if line.startswith("#define FMT_CONVERSION_RATES")
        )
        self.assertIn("validated=%s", conversion_macro)
        self.assertIn("sent=%s", conversion_macro)
        self.assertIn("no_signal=%s", conversion_macro)

    def test_async_dirty_lifecycle_records_are_retried_before_reconciliation(self):
        retry = function_body(self.async_executor, "void RetryPendingPersistence(")
        self.assertIn("if(!m_pendingAsyncTrades[i].persisted)", retry)
        self.assertIn("PersistLifecycle(", retry)
        self.assertIn("ASYNC_JOURNAL_FAILED", retry)
        self.assertIn("ASYNC_JOURNAL_RESOLVED", retry)
        self.assertIn("RemovePendingAt(i);", retry)
        self.assertIn("RetryPendingPersistence();", self.async_timeout_body)


if __name__ == "__main__":
    unittest.main()
