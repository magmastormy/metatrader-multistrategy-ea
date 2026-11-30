import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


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


class IntentTraceContractTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.trace = (ROOT / "Core" / "Utils" / "IntentTrace.mqh").read_text(encoding="utf-8")
        cls.signals = (ROOT / "Core" / "Orchestration" / "SignalGenerator.mqh").read_text(encoding="utf-8")
        cls.consensus = (ROOT / "Core" / "Management" / "ConsensusEngine.mqh").read_text(encoding="utf-8")
        cls.enterprise_manager = (ROOT / "Core" / "Management" / "EnterpriseStrategyManager.mqh").read_text(encoding="utf-8")
        cls.position_lifecycle = (ROOT / "Core" / "Management" / "PositionLifecycleManager.mqh").read_text(encoding="utf-8")
        cls.candidate = (ROOT / "Core" / "Orchestration" / "CandidateBuilder.mqh").read_text(encoding="utf-8")
        cls.orchestrator = (ROOT / "Core" / "Orchestration" / "EAOrchestrator.mqh").read_text(encoding="utf-8")
        cls.executor = (ROOT / "Core" / "Orchestration" / "TradeExecutor.mqh").read_text(encoding="utf-8")
        cls.trade_manager = (ROOT / "Core" / "Trading" / "TradeManager.mqh").read_text(encoding="utf-8")
        cls.autonomous_ea = (ROOT / "MultiStrategyAutonomousEA.mq5").read_text(encoding="utf-8")
        cls.testing_ea = (ROOT / "MultiStrategyTestingEA.mq5").read_text(encoding="utf-8")
        cls.position_store = (ROOT / "Core" / "Position" / "PositionMgrStateStore.mqh").read_text(encoding="utf-8")
        cls.lifecycle = (ROOT / "Core" / "Management" / "StrategyLifecycle.mqh").read_text(encoding="utf-8")
        cls.generate_body = function_body(cls.signals, "bool GenerateSignals(")
        cls.select_body = function_body(cls.signals, "void SelectSymbolsForEval(")
        cls.evaluate_body = function_body(cls.signals, "void EvaluateSymbol(")
        cls.process_signals_body = function_body(cls.orchestrator, "void GenerateAndProcessSignals(")
        cls.process_new_bars_body = function_body(cls.orchestrator, "void ProcessNewBars(")
        cls.lifecycle_bar_body = function_body(cls.lifecycle, "void CStrategyLifecycle::OnNewBar(")

    def test_id_uses_replay_stable_symbol_bar_and_timeframe(self):
        build_id = function_body(self.trace, "static string BuildId(")
        self.assertIn('if(symbol == "" || eventTime <= 0 || scope == "")', build_id)
        self.assertIn('StringFormat("INT-%d-%I64d-%s-%s-%s", (int)timeframe, (long)eventTime, modeCode, scope, symbol)', build_id)

    def test_all_consensus_callers_supply_scoped_ids(self):
        self.assertIn('"LIFECYCLE");', self.position_lifecycle)
        self.assertIn("EVAL_MODE_INTRABAR, lifecycleIntentId);", self.position_lifecycle)
        self.assertNotIn('const string intentId = ""', self.consensus)
        self.assertNotIn('const string intentId = ""', self.enterprise_manager)

    def test_consensus_events_and_signal_result_share_the_id(self):
        self.assertIn("BuildId(symbol, decisionBarTime", self.signals)
        self.assertIn("evalMode, intentId);", self.signals)
        self.assertIn("results[managerIdx].intentId = intentId;", self.signals)
        self.assertIn("| intent_id=%s", self.consensus)
        self.assertIn("intentTag);", self.consensus)

    def test_post_consensus_rejections_keep_specific_reasons(self):
        build_candidate = function_body(self.candidate, "bool BuildCandidate(")
        self.assertIn("candidate.intentId = intentId;", build_candidate)
        self.assertIn("RejectCandidate(candidate, riskResult.message)", build_candidate)
        self.assertIn('"POST_CONSENSUS"', self.orchestrator)
        self.assertIn("validation.vetoReason", self.orchestrator)
        self.assertIn("candidate.failureReason", self.orchestrator)

    def test_scan_rotation_selects_only_due_live_managers(self):
        self.assertIn("bool evaluated;", self.signals)
        self.assertIn("GetEvaluationTimeframe()", self.select_body)
        self.assertIn("iTime(m_symbols[idx], timeframe, 0)", self.select_body)
        self.assertIn("m_lastEvalBar[idx]", self.select_body)
        self.assertIn("GetStrategyCount()", self.select_body)
        self.assertIn("IsStrategyLiveVotingEnabled(", self.enterprise_manager)
        self.assertNotIn("m_pendingSymbols", self.signals)

    def test_scan_attempt_is_committed_only_after_consensus_returns(self):
        call_index = self.evaluate_body.index(
            "manager.GetConsensusSignalForSymbolWithConfluenceMode("
        )
        commit_index = self.evaluate_body.index(
            "m_lastEvalBar[managerIdx] = decisionBarTime;"
        )
        self.assertLess(call_index, commit_index)
        self.assertIn("results[managerIdx].evaluated = true;", self.evaluate_body)
        self.assertIn("results[managerIdx].vetoReason = \"no_actionable_consensus\";", self.evaluate_body)

    def test_heartbeat_counts_completed_evaluations_not_result_slots(self):
        self.assertIn("if(!newBarSignals[i].evaluated)", self.process_signals_body)
        self.assertIn("m_heartbeat.IncScansAttempted();", self.process_signals_body)
        signal_index = self.process_signals_body.index("m_heartbeat.IncSignalsGenerated();")
        gate_index = self.process_signals_body.index("if(!canOpenNewTrades)", signal_index)
        self.assertLess(signal_index, gate_index)

    def test_strategy_lifecycle_uses_each_configured_timeframe(self):
        self.assertIn("GetEvaluationTimeframe()", self.enterprise_manager)
        self.assertIn("ProcessDueNewBars(", self.orchestrator)
        self.assertIn("GetStrategyTimeframe(i)", self.enterprise_manager)
        self.assertIn("m_lastStrategyBar[i]", self.enterprise_manager)
        self.assertIn("strategyIndex", self.lifecycle)
        self.assertIn("strategy.OnNewBar(symbol, strategyTimeframe);", self.lifecycle)

    def test_every_strategy_bar_is_checked_independently_of_evaluation_bar(self):
        lifecycle_call = self.process_new_bars_body.index(
            "m_enterpriseManagers[i].ProcessDueNewBars(symbol);"
        )
        evaluation_gate = self.process_new_bars_body.index(
            "if(currentBar <= 0 || !scanReg.CheckNewBar(symbol, currentBar)) continue;"
        )
        self.assertLess(lifecycle_call, evaluation_gate)

    def test_shared_lifecycle_maintenance_precedes_scoped_callbacks_once(self):
        manager_source = self.enterprise_manager
        due_body = function_body(manager_source, "void CEnterpriseStrategyManager::ProcessDueNewBars(")
        self.assertIn("bool strategyDue[32];", due_body)
        self.assertIn("ArrayInitialize(strategyDue, false);", due_body)
        self.assertIn("strategyDue[i] = true;", due_body)
        maintenance_index = due_body.index("m_lifecycle.PrepareNewBar(")
        callback_index = due_body.index("m_lifecycle.OnNewBar(symbol, timeframe, i);")
        self.assertLess(maintenance_index, callback_index)

    def test_shared_lifecycle_maintenance_owns_cleanup_and_regime_updates(self):
        maintenance_body = function_body(
            self.lifecycle, "void CStrategyLifecycle::PrepareNewBar("
        )
        self.assertIn("drawingManager.CleanupOldObjects();", maintenance_body)
        self.assertIn("regimeDetector.Update();", maintenance_body)
        self.assertIn("PrepareNewBar(symbol, timeframe);", self.lifecycle_bar_body)
        self.assertNotIn("regimeDetector.Update();", self.lifecycle_bar_body)

    def test_evaluate_symbol_validates_arrays_before_symbol_access(self):
        guard = "if(managerIdx < 0 || managerIdx >= ArraySize(m_symbols) ||"
        self.assertIn(guard, self.evaluate_body)
        self.assertLess(
            self.evaluate_body.index(guard),
            self.evaluate_body.index("const string symbol = m_symbols[managerIdx];"),
        )

    def test_both_entry_points_forward_deal_adds_to_scalp_reconciliation(self):
        for name, source in (("autonomous", self.autonomous_ea), ("testing", self.testing_ea)):
            with self.subTest(source=name):
                handler = function_body(source, "void OnTradeTransaction(")
                trade_index = handler.index(
                    "GetTradeManager().ProcessTradeTransaction(trans, request, result)"
                )
                scalp_guard = "if(trans.type == TRADE_TRANSACTION_DEAL_ADD)"
                self.assertIn(scalp_guard, handler)
                scalp_guard_index = handler.index(scalp_guard)
                scalp_call = handler.index(
                    "ProcessScalpDealConfirmed(trans.deal, trans.order)"
                )
                feedback_index = handler.index(
                    "ProcessManagerTradeTransactions(trans, request, result)"
                )
                self.assertLess(trade_index, scalp_guard_index)
                self.assertLess(scalp_guard_index, scalp_call)
                self.assertLess(scalp_call, feedback_index)

    def test_execution_receipt_is_joinable_to_its_intent(self):
        self.assertIn("newBarSignals[i].intentId", self.orchestrator)
        self.assertIn("candidate.intentId", self.executor)
        self.assertIn("| order=%I64u | deal=%I64u | intent_id=%s", self.trade_manager)
        self.assertIn('"EXECUTION",', self.orchestrator)
        self.assertIn("UpsertIntentPositionMap((ulong)provPosId, candidate.intentId)", self.orchestrator)
        self.assertIn("GetPendingCloseProfits(positionIds, profits, predictionIds, intentIds)", self.orchestrator)
        self.assertIn("[INTENT-OUTCOME]", self.orchestrator)
        self.assertIn("string intentId;", self.position_store)
        self.assertIn("RemovePositionIntentId", self.position_store)


if __name__ == "__main__":
    unittest.main()
