from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[1]


def read(relative):
    return (ROOT / relative).read_text(encoding="utf-8-sig")


def function_body(source, name):
    start = source.find(name)
    if start < 0:
        raise AssertionError(f"missing function: {name}")
    if name.startswith("def "):
        lines = source[start:].splitlines()
        base_indent = len(lines[0]) - len(lines[0].lstrip())
        body = []
        for line in lines[1:]:
            indent = len(line) - len(line.lstrip())
            if line.strip() and indent <= base_indent:
                break
            body.append(line)
        return "\n".join(body)
    opening = source.find("{", start)
    if opening < 0:
        raise AssertionError(f"missing body: {name}")
    depth = 0
    for index in range(opening, len(source)):
        if source[index] == "{":
            depth += 1
        elif source[index] == "}":
            depth -= 1
            if depth == 0:
                return source[opening + 1:index]
    raise AssertionError(f"unterminated body: {name}")


class OptionalAIContractTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.entry = read("MultiStrategyAutonomousEA.mq5")
        cls.orchestrator = read("Core/Orchestration/EAOrchestrator.mqh")
        cls.registry = read("Core/Strategy/StrategyRegistry.mqh")
        cls.resolver = read("Core/Orchestration/OrchestratorModeResolver.mqh")
        cls.manager_state = read("Core/Management/StrategyRegistryState.mqh")
        cls.consensus = read("Core/Management/ConsensusEngine.mqh")
        cls.python = read("Core/Strategy/PythonBridgeAIStrategyAdapter.mqh")
        cls.onnx = read("Core/Strategy/OnnxAIStrategyAdapter.mqh")
        cls.transport = read("Core/Utils/PyBridgeTransport.mqh")
        cls.features = read("Core/AI/AIFeatureVectorBuilder.mqh")
        cls.strategy_interface = read("Interfaces/IStrategy.mqh")
        cls.server = read("Python/zmq_server.py")
        cls.trainer = read("Python/train_model.py")

    def test_optional_ai_is_opt_in(self):
        for name in (
            "InpEnableAIMode", "InpEnableNeuralNetwork", "InpEnableTransformer",
            "InpEnableEnsemble", "InpEnableOnnxAI", "InpEnablePythonBridgeAI",
        ):
            with self.subTest(name=name):
                self.assertRegex(self.entry, rf"input\s+bool\s+{name}\s*=\s*false\s*;")
        self.assertRegex(self.entry, r"InpPythonBridgeMode\s*=\s*PYTHON_BRIDGE_OFF")

    def test_bridge_off_is_not_initialized(self):
        body = function_body(self.transport, "bool CPyBridgeTransport::CompleteInitialization(")
        self.assertIn("if(m_mode == PYTHON_BRIDGE_OFF)", body)
        self.assertIn("m_initialized = false;", body)
        self.assertIn("return false;", body)

    def test_bridge_is_ready_before_ai_registration(self):
        body = function_body(self.orchestrator, "bool Initialize(")
        allocation = body.find("InitializePythonBridge();")
        self.assertGreaterEqual(allocation, 0)
        self.assertLess(allocation, body.index("InitializeAISubsystems()"))
        self.assertNotRegex(body, r"if\(!InitializeAISubsystems\(\)\)\s*\{[^}]*CleanupOnInitFailure\(\)")
        bridge = function_body(self.orchestrator, "bool InitializePythonBridge(")
        self.assertIn("m_pythonBridge = new CPythonBridge();", bridge)
        self.assertIn("g_pythonBridge = m_pythonBridge;", bridge)

    def test_bridge_allocation_is_conditional_and_cleared(self):
        bridge = function_body(self.orchestrator, "bool InitializePythonBridge(")
        off = bridge.index("m_config.pythonBridgeMode == PYTHON_BRIDGE_OFF")
        self.assertIn("return true;", bridge[off:bridge.index("m_pythonBridge = new CPythonBridge();")])
        for method in ("void Shutdown(", "void CleanupOnInitFailure("):
            self.assertIn("g_pythonBridge = NULL;", function_body(self.orchestrator, method))

    def test_adapters_are_released_before_bridge_teardown(self):
        for method in ("void Shutdown(", "void CleanupOnInitFailure("):
            body = function_body(self.orchestrator, method)
            self.assertIn("ReleaseEnterpriseManagers();", body)
            self.assertLess(body.index("ReleaseEnterpriseManagers();"), body.index("m_pythonBridge.Shutdown();") if "m_pythonBridge.Shutdown();" in body else body.index("delete m_pythonBridge;"))

    def test_enterprise_registration_waits_for_definitions(self):
        body = function_body(self.orchestrator, "bool Initialize(")
        self.assertLess(body.index("BuildStrategyRegistry(strategyFlags)"), body.index("InitializeEnterpriseManagers()"))
        self.assertLess(body.index("BuildStrategyRegistry(strategyFlags)"), body.index("SyncEnabledWithRegistry()"))

    def test_runtime_mode_resolution_waits_for_ai_registration(self):
        definitions = function_body(self.orchestrator, "bool BuildStrategyRegistry(")
        self.assertNotIn("ResolveEffectiveEAMode();", definitions)
        preparation = function_body(self.orchestrator, "bool PrepareCatalogAIAdapter(")
        self.assertNotIn("ResolveEffectiveEAMode()", preparation)
        body = function_body(self.orchestrator, "bool Initialize(const SOrchestratorConfig& config)")
        self.assertLess(body.index("InitializeAISubsystems()"), body.index("ResolveEffectiveEAMode();"))
        self.assertIn("m_liveAuthority.Configure(effectiveMode", body)
        self.assertIn("LogAIRuntimeTopology();", body[body.index("ResolveEffectiveEAMode();"):])

    def test_python_ai_is_included_in_subsystem_activation(self):
        self.assertIn("m_config.enablePythonBridgeAI", function_body(self.orchestrator, "bool InitializeAISubsystems("))

    def test_python_adapter_validates_injected_risk_manager(self):
        self.assertIn("m_unifiedRiskManager", self.python)
        validation = function_body(self.python, "virtual bool ValidateRiskManagerInjection(")
        self.assertIn("m_unifiedRiskManager != NULL", validation)
        self.assertNotIn("return false;", validation)
        self.assertIn("m_unifiedRiskManager", function_body(self.python, "virtual bool InitializeAI("))

    def test_registry_active_counts_require_live_readiness(self):
        for name in ("int GetActiveIndicatorCount(", "int GetActiveAICount("):
            body = function_body(self.registry, name)
            self.assertIn("registered", body)
            self.assertIn("initialized", body)
            self.assertIn("healthy", body)
        active = function_body(self.registry, "bool IsStrategyActive(")
        self.assertIn("IsStrategyEligible(name)", active)
        self.assertIn("IsStrategyInitialized(name)", active)
        self.assertIn("m_descriptors[index].healthy", active)
        marked = function_body(self.registry, "bool MarkRegistered(")
        self.assertNotRegex(marked, r"\.initialized\s*=\s*ok\s*;")
        self.assertIn("MarkHealthy", self.registry)
        eligibility = function_body(self.registry, "bool IsStrategyEligible(")
        self.assertIn("modeEnabled", eligibility)
        self.assertNotIn("registered", eligibility)
        state = function_body(self.manager_state, "bool CStrategyRegistryState::RegisterStrategy(")
        self.assertIn("IsStrategyEligible(name)", state)
        self.assertIn("MarkRegistered(name, true)", state)
        self.assertIn("MarkInitialized(name, true)", state)
        self.assertIn("MarkHealthy(name, strategy.IsStrategyHealthy())", state)

    def test_symbol_roster_uses_eligibility_before_initialization(self):
        body = function_body(self.orchestrator, "bool InitializeEnterpriseManagers(")
        self.assertIn("GetEligibleAICount()", body)
        self.assertNotIn("GetActiveAICount()", body)

    def test_registry_status_does_not_call_eligibility_active(self):
        report = function_body(self.registry, "string BuildStatusReport(")
        self.assertIn('"ELIGIBLE"', report)
        self.assertIn('"UNHEALTHY"', report)
        self.assertIn('"ACTIVE"', report)

    def test_live_voter_requires_runtime_health(self):
        body = function_body(self.consensus, "bool CConsensusEngine::IsStrategyLiveVoter(")
        self.assertIn("IsStrategyHealthy", body)
        self.assertIn("IsStrategyHealthy", self.strategy_interface)
        state = function_body(self.manager_state, "bool CStrategyRegistryState::RegisterStrategy(")
        self.assertIn("strategy.IsStrategyHealthy()", state)

    def test_temporary_health_loss_does_not_disable_adapter(self):
        body = function_body(self.consensus, "void CConsensusEngine::SyncEnabledWithRegistry(")
        self.assertIn("IsStrategyEligible(entryName)", body)
        self.assertIn("IsStrategyInitialized(entryName)", body)
        self.assertIn("strategy.ValidateParameters()", body)
        self.assertNotIn("strategy.IsStrategyHealthy()", body)
        self.assertIn("strategy.IsStrategyHealthy()", function_body(self.consensus, "bool CConsensusEngine::IsStrategyLiveVoter("))

    def test_ai_only_does_not_degrade_to_missing_indicators(self):
        body = function_body(self.resolver, "static ENUM_EA_MODE ResolveEffectiveEAMode(")
        self.assertIn("no_live_strategy_voters", body)
        ai_only_branch = body[body.index("configuredMode == EA_MODE_AI_ONLY"):].split("else if", 1)[0]
        self.assertIn("activeIndicators > 0", ai_only_branch)
        self.assertIn("no_live_strategy_voters", ai_only_branch)
        self.assertNotRegex(ai_only_branch, r"else\s+effectiveMode\s*=\s*EA_MODE_INDICATOR_ONLY\s*;")

    def test_ai_only_startup_requires_a_healthy_live_ai_voter(self):
        body = function_body(self.orchestrator, "bool Initialize(")
        self.assertIn("HasHealthyAILiveVoter()", body)
        self.assertIn("AI_ONLY", body)
        self.assertIn("CleanupOnInitFailure();", body[body.index("AI_ONLY"):])
        voter = function_body(self.orchestrator, "bool HasHealthyAILiveVoter(")
        self.assertIn("descriptor.isAI", voter)
        self.assertIn("IsStrategyEligible(descriptor.name)", voter)
        self.assertIn("IsStrategyEnabled(strategyIndex)", voter)
        self.assertIn("IsStrategyLiveVotingEnabled(strategyIndex)", voter)
        self.assertIn("strategy.IsStrategyHealthy()", voter)

    def test_python_preparation_defers_risk_initialization_to_registration(self):
        body = function_body(self.orchestrator, "bool PrepareCatalogAIAdapter(")
        self.assertIn("pAdapter.SetPythonBridge(m_pythonBridge);", body)
        self.assertNotIn("pAdapter.InitializeAI(symbol, tf, NULL)", body)

    def test_bridge_health_is_bounded_before_ai_only_validation(self):
        body = function_body(self.orchestrator, "bool InitializePythonBridge()\n{")
        transport_init = body.index("m_pythonBridge.Initialize(")
        health_check = body.index("m_pythonBridge.SendHeartbeat()")
        self.assertLess(transport_init, health_check)
        startup = function_body(self.orchestrator, "bool Initialize(const SOrchestratorConfig& config)")
        self.assertLess(startup.index("InitializePythonBridge();"), startup.index("HasHealthyAILiveVoter()"))

    def test_python_recovery_does_not_wait_for_dashboard_readiness(self):
        body = function_body(self.orchestrator, "void OnTimer(")
        bridge_check = body[body.index("// Periodic Python Bridge Check"):body.index("if(m_dashboardBridge != NULL && m_dashboardBridge.IsEnabled() && m_bridgesReady")]
        self.assertNotIn("m_bridgesReady", bridge_check)
        self.assertIn("m_pythonBridge.SendHeartbeat();", bridge_check)

    def test_native_model_resource_is_loaded_before_validation(self):
        self.assertIn('#resource "Resources\\\\model.onnx" as uchar model_resource[]', self.entry)
        self.assertNotIn('#resource "Resources\\\\model.onnx" model_resource', self.entry)
        startup = function_body(self.entry, "int OnInit()")
        self.assertIn("ArrayCopy(g_onnxModel, model_resource);", startup)
        self.assertLess(startup.index("ArrayCopy(g_onnxModel, model_resource);"), startup.index("ValidateInputs()"))
        self.assertNotIn("no #resource feeds it", self.entry)

    def test_native_scaler_uses_the_ea_local_resource_directory(self):
        pipeline = read("Core/AI/FeaturePipelineONNX.mqh")
        self.assertIn("LoadParams(m_scalerPath, false, FEATURE_VECTOR_SIZE)", pipeline)
        ready = function_body(pipeline, "virtual bool IsReady()")
        self.assertIn("m_scaler.IsLoaded()", ready)

    def test_native_inference_uses_one_complete_sequence_per_closed_bar(self):
        signal = function_body(self.onnx, "virtual ENUM_TRADE_SIGNAL GetSignal(")
        self.assertIn("m_featurePipeline.BuildSequence(m_symbol, m_timeframe, sequence, ONNX_SEQ_LEN)", signal)
        self.assertIn("m_brain.SetSequence(sequence, ArraySize(sequence))", signal)
        self.assertNotIn("m_brain.PushFeatures(", signal)
        self.assertNotIn("m_cacheRefreshTime) < 10", signal)
        brain = read("AIModules/OnnxBrain.mqh")
        setter = function_body(brain, "void SetSequence(")
        self.assertIn("size != ONNX_SEQ_LEN * ONNX_FEAT_DIM", setter)
        self.assertIn("MathIsValidNumber(sequence[index])", setter)
        self.assertIn("m_full = true;", setter)
        self.assertIn("m_featurePipeline.IsReady()", self.onnx)

    def test_native_sequence_uses_exported_bar_bounded_tick_features(self):
        pipeline = read("Core/AI/FeaturePipelineONNX.mqh")
        sequence = function_body(pipeline, "virtual bool BuildSequence(")
        self.assertIn("iTime(symbol, timeframe, barShift)", sequence)
        self.assertIn("BuildNNFeatureVectorAtTime(", sequence)
        self.assertIn("ticksReady", sequence)
        self.assertIn("m_scaler.Apply(stepFeatures)", sequence)
        self.assertNotIn("BuildFeatures(symbol, timeframe, stepFeatures, barShift)", sequence)

    def test_onnx_initialization_rejects_missing_feature_pipeline(self):
        for name in ("virtual bool Init(", "virtual bool InitializeAI("):
            body = function_body(self.onnx, name)
            self.assertIn("if(m_featurePipeline == NULL)", body)
            self.assertRegex(
                body,
                r"if\s*\(m_featurePipeline\s*==\s*NULL\s*\|\|\s*!m_brain\.IsLoaded\(\)",
            )
            self.assertIn("return false;", body)

    def test_onnx_health_requires_feature_pipeline(self):
        for name in ("virtual bool ValidateParameters(", "virtual bool IsModelHealthy("):
            body = function_body(self.onnx, name)
            self.assertIn("m_featurePipeline != NULL", body)
            self.assertIn("m_brain.IsLoaded()", body)
        self.assertIn("IsModelHealthy()", function_body(self.onnx, "virtual bool IsStrategyHealthy("))

    def test_onnx_initialization_is_idempotent(self):
        body = function_body(self.onnx, "virtual bool InitializeAI(")
        self.assertIn("if(!m_brain.IsLoaded()", body)
        self.assertEqual(body.count("m_brain.Init(m_modelBuffer)"), 1)

    def test_onnx_initializes_before_checking_model_load(self):
        body = function_body(self.onnx, "virtual bool InitializeAI(")
        initialization = body.index("m_brain.Init(m_modelBuffer)")
        self.assertLess(initialization, body.index("if(!m_brain.IsLoaded())", initialization))

    def test_registry_readiness_is_aggregated_across_symbol_managers(self):
        body = function_body(self.orchestrator, "void ReconcileStrategyRegistry(")
        self.assertIn("GetDescriptorCount()", body)
        self.assertIn("GetStrategyName(strategyIndex)", body)
        self.assertIn("manager.GetStrategyPtr(strategyIndex)", body)
        self.assertIn("registered = true;", body)
        self.assertIn("healthy = true;", body)
        self.assertIn("MarkRegistered(descriptor.name, registered,", body)
        self.assertIn("MarkInitialized(descriptor.name, registered)", body)
        self.assertIn("MarkHealthy(descriptor.name, healthy)", body)
        startup = function_body(self.orchestrator, "bool Initialize(const SOrchestratorConfig& config)")
        self.assertLess(startup.index("ReconcileStrategyRegistry();"), startup.index("ResolveEffectiveEAMode();"))
        self.assertLess(startup.index("SyncEnabledWithRegistry();"), startup.rindex("ReconcileStrategyRegistry();"))

    def test_ai_catalog_registration_skips_mode_ineligible_rows(self):
        body = function_body(self.orchestrator, "int RegisterCatalogAIStrategiesForSymbol(")
        eligibility = body.index("IsStrategyEligible(g_strategyCatalog[i].name)")
        self.assertLess(eligibility, body.index("CStrategyFactory::Create"))

    def test_python_inference_uses_verified_universal_schema_and_sequence(self):
        timer = function_body(self.python, "virtual void OnTimer(")
        self.assertIn("m_connected", timer)
        self.assertIn("m_unifiedRiskManager == NULL", timer)
        self.assertIn("BuildPythonFeatureSequence", timer)
        self.assertNotIn("BuildFeatures(m_symbol, m_timeframe, features, 1)", timer)
        self.assertIn("m_pythonBridge.IsConnected()", timer)
        self.assertIn("PYTHON_BASE_FEATURE_COUNT", timer)
        self.assertIn("PYTHON_BASE_SEQUENCE_LENGTH", timer)
        builder = function_body(self.features, "static bool BuildPythonFeatureSequence(")
        self.assertIn("BuildNNFeatureVector", builder)
        self.assertIn("PYTHON_BASE_FEATURE_COUNT", builder)
        self.assertIn("ArraySize(features) != FEATURE_VECTOR_SIZE", builder)
        self.assertIn("sequence[step * PYTHON_BASE_FEATURE_COUNT + i]", builder)
        self.assertNotIn("projected[48]", builder)
        self.assertIn("projected[49]", builder)
        self.assertIn("projected[55] = 0.0;", builder)
        self.assertIn("projected[56] = 1.0;", builder)
        self.assertIn("#define PYTHON_BASE_FEATURE_COUNT", read("AIModules/AIConfig.mqh"))
        self.assertIn("#define PYTHON_BASE_SEQUENCE_LENGTH", read("AIModules/AIConfig.mqh"))
        self.assertIn("PYTHON_BASE_SEQUENCE_LENGTH * PYTHON_BASE_FEATURE_COUNT", timer)
        health = function_body(self.python, "virtual bool IsStrategyHealthy(")
        self.assertIn("IsModelHealthy()", health)
        self.assertIn("m_unifiedRiskManager != NULL", health)
        self.assertIn('m_predictionMode == "ensemble"', health)
        self.assertIn("m_familyId == -1", health)
        timer_probabilities = timer[timer.index("double buyProb"):timer.index("m_cachedSignal = signal")]
        self.assertIn("buyProb + sellProb + holdProb", timer_probabilities)
        self.assertIn("MathAbs", timer_probabilities)
        self.assertIn("PYTHON_INVALID_PROBABILITIES", timer_probabilities)
        self.assertIn("m_cachedConfidence = (signal == TRADE_SIGNAL_NONE) ? 0.0 : confidence;", timer)

    def test_python_server_rejects_incompatible_family_sequence(self):
        body = function_body(self.server, "def _predict_family(")
        self.assertIn("features_flat.size != seq_len * feat_count", body)
        self.assertIn('"error"', body)
        initialization = function_body(self.python, "virtual bool InitializeAI(")
        self.assertIn('m_predictionMode != "ensemble"', initialization)
        self.assertIn("m_familyId != -1", initialization)
        timer = function_body(self.python, "virtual void OnTimer(")
        self.assertIn('m_predictionMode, -1, ""', timer)

    def test_stat_arb_bridge_unavailability_is_nonfatal(self):
        validation = function_body(self.entry, "bool ValidateInputs(")
        fragment = "InpEnableStatisticalArbitrage && InpPythonBridgeMode == PYTHON_BRIDGE_OFF"
        index = validation.find(fragment)
        self.assertGreaterEqual(index, 0, "bridge-OFF stat-arb override must be disclosed")
        block_end = validation.find(";", index)
        self.assertNotIn("valid = false;", validation[index:block_end])

    def test_feature_metadata_exports_full_vector(self):
        names = function_body(self.features, "static string GetFeatureNamesStatic(")
        self.assertIn("for(int i = 0; i < FEATURE_VECTOR_SIZE; i++)", names)
        self.assertNotIn("for(int i = 0; i < 65; i++)", names)
        self.assertIn('"closeVsSma50Atr"', names)
        self.assertNotIn('"closeVsEma100Atr"', names)

    def test_ai_features_require_complete_raw_history(self):
        body = function_body(self.features, "static bool BuildNNFeatureVector(")
        self.assertIn("RawSeriesReady(symbol, timeframe, barShift, 257)", body)
        readiness = function_body(self.features, "static bool RawSeriesReady(")
        self.assertIn("CopyRates(", readiness)
        self.assertIn("MathIsValidNumber", readiness)
        self.assertIn("return false;", readiness)

    def test_ai_features_reject_unavailable_indicator_buffers(self):
        body = function_body(self.features, "static bool BuildNNFeatureVector(")
        self.assertIn("IndicatorReadsReady(", body)
        self.assertNotIn(": 50.0;", body)
        readiness = function_body(self.features, "static bool IndicatorReadsReady(")
        self.assertIn("INVALID_HANDLE", readiness)
        self.assertIn("IndicatorValueReady(", readiness)
        strict_read = function_body(self.features, "static bool IndicatorValueReady(")
        self.assertIn("CopyBuffer(", strict_read)
        self.assertIn("EMPTY_VALUE", strict_read)

    def test_python_projection_rejects_unavailable_indicators(self):
        body = function_body(self.features, "static bool BuildPythonFeatureSequence(")
        for read in ("hSma200", "hAtr14"):
            self.assertIn(f"IndicatorValueReady({read}, 0, barShift,", body)
        self.assertNotIn("GetIndicatorValue(", body)

    def test_nn_feature_builder_does_not_allocate_unused_sma_handle(self):
        body = function_body(self.features, "static bool BuildNNFeatureVector(")
        self.assertNotIn("int hSma50", body)

    def test_trainer_separates_python_and_local_onnx_contracts(self):
        self.assertIn('default="Python/model.onnx"', self.trainer)
        self.assertIn('"--deployment-target"', self.trainer)
        self.assertIn('choices=["python-bridge", "mt5-onnx"]', self.trainer)
        main = function_body(self.trainer, "def main(")
        validation = function_body(self.trainer, "def validate_deployment_target(")
        self.assertIn("validate_deployment_target(args, seq_len,", main)
        self.assertIn("mt5-onnx", validation)
        self.assertIn("AI_ONNX_SEQ_LEN", self.trainer)
        self.assertIn("AI_FEATURE_VECTOR_SIZE", self.trainer)
        self.assertIn("PYTHON_BASE_SEQUENCE_LENGTH", self.trainer)
        self.assertIn("PYTHON_BASE_FEATURE_COUNT", self.trainer)
        self.assertIn("n_features=train_split[0].shape[2]", main)
        self.assertIn("feature_profile=args.deployment_target", main)
        publication_start = self.trainer.index("def _publish_training_artifacts(")
        publication = self.trainer[publication_start:self.trainer.index("\ndef ", publication_start + 1)]
        self.assertIn("np.savez_compressed(", publication)
        self.assertIn("sequence_length=metadata.seq_len", publication)
        self.assertIn("feature_count=metadata.n_features", publication)
        self.assertIn("scaler_mean=scaler.mean_", publication)
        self.assertIn("scaler_scale=scaler.scale_", publication)

    def test_native_feature_width_is_validated_before_scaler_persistence(self):
        main = function_body(self.trainer, "def main(")
        dataset = main.index("raw_train_split, raw_val_split, raw_test_split, annualization = build_dataset_splits(")
        scaling = main.index("train_split, val_split, test_split, scaler = _scale_splits(")
        validation = main.index("validate_deployment_target(args, seq_len,", dataset)
        self.assertLess(dataset, validation)
        self.assertLess(validation, scaling)
        self.assertIn("expected_feature_count=", main[dataset:scaling])

    def test_exported_deriv_features_cannot_silently_bypass_expansion(self):
        source = read("Python/data_pipeline.py")
        self.assertIn('def validate_exported_feature_schema(', source)
        loader = source[source.index("feature_cols = exported_feature_columns(symbol_df)"):]
        self.assertIn("validate_exported_feature_schema(", loader)
        self.assertIn("family_id=family_id", loader)

    def test_nn_features_match_python_normalization_semantics(self):
        body = function_body(self.features, "static bool BuildNNFeatureVector(")
        self.assertIn(
            "features[48] = (atr14 > 1e-9) ? ((close - ComputeRollingMeanClose(symbol, timeframe, barShift, 50)) / (atr14 + 1e-9)) : 0.0;",
            body,
        )
        for feature, lag in zip(range(30, 35), (2, 3, 5, 8, 13)):
            self.assertIn(
                f"features[{feature}] = (atrLag > 1e-9) ? (GetLogReturn(symbol, timeframe, barShift + {lag}) / (atrLag + 1e-9)) : 0.0;",
                body,
            )
        self.assertIn("IndicatorValueReady(hAtr14, 0, barShift + 2, atrLag)", body)
        self.assertIn("IndicatorValueReady(hAtr14, 0, barShift + 13, atrLag)", body)
        self.assertIn("IndicatorValueReady(hAtr14, 0, barShift + 1, atrLag)", body)
        self.assertIn("features[43] = (atrLag > 1e-9) ? (macdLag1 / (atrLag + 1e-9)) : 0.0;", body)
        self.assertIn(
            "features[69] = macdHistNorm - ((atrLag > 1e-9) ? (macdLag1 / (atrLag + 1e-9)) : 0.0);",
            body,
        )


if __name__ == "__main__":
    unittest.main()
