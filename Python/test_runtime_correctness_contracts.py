from __future__ import annotations

import json
import re
import sys
import tempfile
import unittest
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Python"))

import safe_pickle
import train_common
from train_common import save_train_meta, stacker_fit_indices
from zmq_server import SignalServer, get_feature_count


def function_body(source: str, signature: str) -> str:
    definitions = list(re.finditer(re.escape(signature) + r"[^;{]*\{", source))
    if not definitions:
        raise AssertionError(f"Function definition not found: {signature}")
    opening = definitions[-1].end() - 1
    depth = 0
    for position in range(opening, len(source)):
        if source[position] == "{":
            depth += 1
        elif source[position] == "}":
            depth -= 1
            if depth == 0:
                return source[opening + 1:position]
    raise AssertionError(f"Unclosed function: {signature}")


class _Onnx:
    def __init__(self, probabilities):
        self.probabilities = probabilities

    def run(self, _outputs, _inputs):
        return [np.asarray(self.probabilities, dtype=np.float32)]


ONNX_PROBS = np.exp([1.0, 2.0, 3.0]) / np.exp([1.0, 2.0, 3.0]).sum()


class _Scaler:
    def __init__(self):
        self.values = None

    def transform(self, values):
        self.values = values.copy()
        return values


class _Ridge:
    def __init__(self):
        self.values = None

    def predict(self, values):
        self.values = values.copy()
        return np.array([0.25])


class _Tree:
    def predict_proba(self, _features):
        return np.array([[0.6, 0.1, 0.3]], dtype=np.float32)


class StackerContractTests(unittest.TestCase):
    def test_stacker_uses_the_restricted_pickle_loader(self):
        self.assertIs(train_common.safe_pickle_load, safe_pickle.safe_pickle_load)

    def test_family_stacker_uses_sell_hold_buy_for_every_base(self):
        server = SignalServer.__new__(SignalServer)
        scaler, ridge = _Scaler(), _Ridge()
        server.family_models = {
            0: {
                "onnx": _Onnx([[1.0, 2.0, 3.0]]),
                "onnx_input": "features",
                "lgbm": _Tree(),
                "catboost": _Tree(),
                "xgboost": _Tree(),
                "stacker": {"scaler": scaler, "ridge": ridge, "n_base_models": 4},
            }
        }
        result = server._predict_family(np.zeros(60 * get_feature_count(0), dtype=np.float32), 0, "universal")
        self.assertEqual(result["stacker_signal"], 0.25)
        expected = [*ONNX_PROBS, *([0.6, 0.1, 0.3] * 3)]
        np.testing.assert_allclose(scaler.values[0], expected, rtol=1e-6, atol=1e-7)

    def test_asset_stacker_preserves_onnx_hold_and_canonical_order(self):
        server = SignalServer.__new__(SignalServer)
        server.asset_class_models = {}
        scaler, ridge = _Scaler(), _Ridge()
        server.asset_class_models[0] = {
            "onnx": _Onnx([[1.0, 2.0, 3.0]]),
            "onnx_input": "features",
            "lgbm": _Tree(),
            "stacker": {"scaler": scaler, "ridge": ridge},
        }
        result = server._predict_asset_class(np.zeros(60 * get_feature_count(asset_class=0), dtype=np.float32), 0, "universal")
        self.assertAlmostEqual(result["onnx_hold"], float(ONNX_PROBS[1]), places=7)
        expected = [*ONNX_PROBS, 0.6, 0.1, 0.3]
        np.testing.assert_allclose(scaler.values[0], expected, rtol=1e-6, atol=1e-7)

    def test_missing_base_probabilities_fail_closed_instead_of_fabricating(self):
        server = SignalServer.__new__(SignalServer)
        server.asset_class_models = {
            0: {
                "onnx": _Onnx([[1.0, 2.0, 3.0]]),
                "onnx_input": "features",
                "stacker": {"scaler": _Scaler(), "ridge": _Ridge()},
            }
        }
        result = server._predict_asset_class(
            np.zeros(60 * get_feature_count(asset_class=0), dtype=np.float32), 0, "universal"
        )
        self.assertNotIn("stacker_signal", result)
        self.assertIn("Stacker base probabilities unavailable", result["error"])


class TrainingMetadataTests(unittest.TestCase):
    def test_stacker_requires_label_end_metadata_for_every_base(self):
        with tempfile.TemporaryDirectory() as directory:
            paths = []
            timestamps = np.array(["2024-01-01", "2024-01-02"], dtype="datetime64[ns]")
            for name in ("a", "b"):
                path = str(Path(directory) / name)
                paths.append(path)
                save_train_meta(
                    path, timestamps, train_label_end=timestamps
                )
                meta_path = Path(path + ".trainmeta.json")
                metadata = json.loads(meta_path.read_text(encoding="utf-8"))
                del metadata["train_label_end"]
                meta_path.write_text(json.dumps(metadata), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "label-end metadata"):
                stacker_fit_indices(np.array(["2024-01-03", "2024-01-04"], dtype="datetime64[ns]"), 0, paths)

    def test_stacker_purges_actual_label_overlap_and_never_falls_back(self):
        with tempfile.TemporaryDirectory() as directory:
            path = str(Path(directory) / "base")
            save_train_meta(
                path,
                np.array(["2024-01-01"], dtype="datetime64[ns]"),
                train_label_end=np.array(["2024-01-10"], dtype="datetime64[ns]"),
            )
            timestamps = np.array(["2024-01-03", "2024-01-10", "2024-01-11"], dtype="datetime64[ns]")
            np.testing.assert_array_equal(stacker_fit_indices(timestamps, 0, [path]), [2])
            with self.assertRaisesRegex(ValueError, "no uncontaminated"):
                stacker_fit_indices(timestamps[:2], 0, [path])


class MQLRuntimeContractTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.neural = (ROOT / "AIModules" / "NeuralNetworkStrategy.mqh").read_text(encoding="utf-8")
        cls.weights = (ROOT / "Core" / "Management" / "ConsensusWeightingConfig.mqh").read_text(encoding="utf-8")
        cls.validator = (ROOT / "Core" / "Management" / "PostConsensusValidator.mqh").read_text(encoding="utf-8")
        cls.manager = (ROOT / "Core" / "Management" / "EnterpriseStrategyManager.mqh").read_text(encoding="utf-8")
        cls.orchestrator = (ROOT / "Core" / "Orchestration" / "EAOrchestrator.mqh").read_text(encoding="utf-8")
        cls.ai_engine = (ROOT / "Core" / "Engines" / "AIEngine.mqh").read_text(encoding="utf-8")
        cls.storage = (ROOT / "Core" / "AI" / "NNModelStorage.mqh").read_text(encoding="utf-8")
        cls.consensus = (ROOT / "Core" / "Management" / "ConsensusEngine.mqh").read_text(encoding="utf-8")
        cls.ny_gap = (ROOT / "Strategies" / "NYOpenGapStrategy.mqh").read_text(encoding="cp1252")

    def test_barriers_scan_forward_history_and_hold_until_expiry(self):
        body = function_body(self.neural, "void ResolveBarriers(")
        self.assertIn("iBarShift(", body)
        self.assertIn("iHigh(m_symbol, m_timeframe,", body)
        self.assertIn("iLow(m_symbol, m_timeframe,", body)
        self.assertLess(body.index("iBarShift("), body.index("if(upperHit && lowerHit)"))
        hold = body.index("if(m_barrierBuffer[i].signalClass == 0)")
        self.assertLess(body.index("bool verticalHit"), hold)
        self.assertNotIn("(TimeCurrent() >= m_barrierBuffer[i].expiryTime)", body)
        self.assertIn("scanShift = entryShift - 1", body)

    def test_ai_baseline_initializes_once_and_persists_evidence_time(self):
        body = function_body(self.weights, "double CConsensusWeightingConfig::LoadAIBaseWeight(")
        self.assertIn("GlobalVariableSet(key,", body)
        self.assertIn("GlobalVariableSet(timeKey,", body)
        self.assertIn("GetStrategyWeight(index)", body)
        self.assertLess(body.index("GlobalVariableGet(timeKey)"), body.index("MathExp("))

    def test_all_crisis_thresholds_reach_validator_without_ratio_clamping(self):
        threshold = function_body(self.validator, "double CPostConsensusValidator::GetATRCrisisThreshold(")
        for name in ("m_atrCrisisRatioThreshold", "m_atrCrisisRatioThresholdSynthetic",
                     "m_atrCrisisRatioThresholdVolatility", "m_atrCrisisRatioThresholdDefault"):
            self.assertIn(name, self.validator)
            self.assertIn(f"m_config.{name.removeprefix('m_')}", self.orchestrator)
        self.assertIn("ASSET_DERIV_VOLATILITY", threshold)
        self.assertNotIn("MathMin(rawAtrRatio, 10.0)", self.validator)
        self.assertIn("rawAtrRatio > atrCrisisThreshold", self.validator)

    def test_legacy_online_learning_defaults_off_and_mutation_gate_is_effective(self):
        config = (ROOT / "Core/Orchestration/OrchestratorConfig.mqh").read_text(encoding="utf-8")
        registry = (ROOT / "Core/Registry/NeuralNetRegistry.mqh").read_text(encoding="utf-8")
        self.assertIn("enableNNOnlineTraining = false;", config)
        self.assertIn("enableNNWeightMutation = false;", config)
        self.assertIn("enableNNPseudoLabeling = false;", config)
        self.assertIn("bool             m_enableWeightMutation;", self.neural)
        self.assertIn("m_enableWeightMutation = false;", self.neural)
        setter = function_body(self.neural, "void SetWeightMutationEnabled(")
        self.assertIn("m_enableWeightMutation = enabled;", setter)
        for signature in (
            "void BackpropagateAndUpdate(",
            "void UpdateNormalizationStats(",
            "bool SaveCheckpointAtomic(",
            "void TrainNetwork(",
            "void AddTrainingExample(",
            "void PushTrainingExample(",
        ):
            with self.subTest(signature=signature):
                body = function_body(self.neural, signature)
                self.assertIn("if(!m_enableWeightMutation)\n            return", body)
        features = function_body(self.neural, "bool ExtractFeatures(")
        self.assertIn("if(m_enableWeightMutation)\n            m_regimeTracker.Update(", features)
        barriers = function_body(self.neural, "void ResolveBarriers(")
        self.assertGreaterEqual(barriers.count("if(m_enableWeightMutation)"), 3)
        self.assertIn("return (m_enableOnlineTraining && m_enableWeightMutation && m_initialized);", self.neural)
        self.assertNotIn("SetOnlineTrainingEnabled(true)", registry)
        self.assertNotIn("SetWeightMutationEnabled(true)", registry)
        self.assertNotIn("ConfigureOnlineLearning(true", registry)

    def test_external_llm_is_advisory_and_cannot_mutate_weights(self):
        self.assertNotIn("ApplyLLMReasoningToWeights(", self.ai_engine)
        self.assertNotIn("UpdateStrategyWeight(properName", self.ai_engine)
        self.assertIn("m_lastExternalReasoning = reasoning", self.ai_engine)

    def test_checkpoint_promotion_is_staged_and_backup_recovery_exists(self):
        promotion = function_body(self.storage, "bool NNModelStorage_PromoteTempToPrimary(")
        self.assertNotIn("NNModelStorage_CopyBinaryFile(tempFile, primaryFile)", promotion)
        self.assertIn("FileMove(stagedFile, FILE_COMMON, primaryFile, FILE_REWRITE | FILE_COMMON)", promotion)
        self.assertIn("FILE_REWRITE", promotion)
        self.assertIn("RestorePrimaryFromBackup", self.storage)
        restoration = function_body(self.storage, "bool NNModelStorage_RestorePrimaryFromBackup(")
        self.assertIn("FileMove(stagedFile, FILE_COMMON, primaryFile, FILE_REWRITE | FILE_COMMON)", restoration)
        loader = function_body(self.neural, "bool LoadCheckpoint(")
        self.assertIn("LoadCheckpointFromFile(primaryFile)", loader)
        self.assertIn("NNModelStorage_RestorePrimaryFromBackup(primaryFile, backupFile)", loader)

    def test_checkpoint_rejects_negative_counts_and_missing_checksum(self):
        body = function_body(self.neural, "bool LoadCheckpointFromFile(")
        self.assertIn("persistedTrainCount < 0", body)
        self.assertIn("persistedBarrierCount < 0", body)
        self.assertIn("storedChecksum = (ulong)FileReadLong(fh);", body)
        self.assertNotIn("if(!FileIsEnding(fh))\n        {\n            ulong storedChecksum", body)
        self.assertIn("REJECTED_TRUNCATED_CHECKSUM", body)
        self.assertIn("storedChecksum != computedChecksum", body)
        self.assertIn('m_lastLoadStatus = "LOADED";', body)

    def test_conflict_deadband_honors_zero_and_exact_threshold(self):
        body = function_body(self.consensus, "ENUM_TRADE_SIGNAL CConsensusEngine::EvaluateConsensusInternal(")
        self.assertNotIn("finestDissent", body)
        self.assertNotIn("effectiveDeadband", body)
        self.assertIn("conflictRatio > m_src.GetConflictDeadband()", body)

    def test_ny_prior_close_is_1700_local(self):
        self.assertIn("(windowStartMin + 450) * 60", self.ny_gap)


    def test_active_neural_checkpoint_load_is_transactional_and_strict(self):
        load = function_body(self.neural, 'bool LoadCheckpoint()')
        parse = function_body(self.neural, 'bool LoadCheckpointFromFile(')
        initialize = function_body(self.neural, 'bool Initialize(string symbol, ENUM_TIMEFRAMES timeframe)')
        self.assertIn('CNeuralNetworkStrategy checkpoint;', load)
        self.assertIn('ApplyCheckpointState(checkpoint);', load)
        self.assertIn('persistedTrainCount < 0 || persistedTrainCount > NN_MAX_TRAINING_EXAMPLES', parse)
        self.assertIn('persistedBarrierCount < 0 || persistedBarrierCount > NN_MAX_PERSISTED_SAMPLES', parse)
        self.assertIn('long footerStart = (long)FileTell(fh);', parse)
        self.assertIn('(ulong)footerStart + (ulong)sizeof(long) != FileSize(fh)', parse)
        self.assertIn('REJECTED_TRUNCATED_CHECKSUM', parse)
        self.assertNotIn('MathMin(FileReadInteger(fh)', parse)
        self.assertLess(parse.index('if(!ValidateWeights())'), parse.index('m_lastLoadStatus = "LOADED";'))
        cold_start = initialize[initialize.index('if(!LoadCheckpoint())'):]
        self.assertLess(cold_start.index('ResetModelState();'), cold_start.index('SaveCheckpointAtomic(true);'))


class TrainingExportContractTests(unittest.TestCase):
    def test_exporter_freezes_the_requested_universe_and_aggregate_byte_cap(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        inputs = (ROOT / "Core/Config/SharedEAInputs.mqh").read_text(encoding="utf-8")
        expected = re.search(r'InpSymbolsToTrade\s*=\s*"([^"]*)"', inputs).group(1)
        self.assertIn(f'InpExportSymbols        = "{expected}"', exporter)
        self.assertIn("InpMaxDatasetBytes      = 40000000000", exporter)

    def test_exporter_writes_the_canonical_native_seventy_feature_schema(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        header = function_body(exporter, "string BuildCSVHeader(")
        self.assertIn('"symbol,timeframe,date,open,high,low,close,volume,spread"', header)
        self.assertIn("feature_%02d", header)
        self.assertNotIn("tick_volume", header)
        self.assertIn("rates[i].spread", exporter)
        self.assertNotIn('row += ",";', exporter.replace(" ", ""))

    def test_indicator_readiness_attempts_calculation_before_rejecting_negative_bars(self) -> None:
        builder = (ROOT / "Core/AI/AIFeatureVectorBuilder.mqh").read_text(encoding="utf-8")
        value_ready = function_body(builder, "static bool IndicatorValueReady(")
        reads_ready = function_body(builder, "static bool IndicatorReadsReady(")
        self.assertIn("CopyBuffer(handle, buffer, shift, 1, bufferValue)", value_ready)
        self.assertNotIn("BarsCalculated(handle) < shift + 1", value_ready)
        self.assertNotIn("BarsCalculated(handles[i]) < requiredShift + 1", reads_ready)

    def test_historical_tick_trimming_keeps_loop_bounds_within_the_retained_array(self) -> None:
        builder = (ROOT / "Core/AI/AIFeatureVectorBuilder.mqh").read_text(encoding="utf-8")
        ofi = function_body(builder, "static bool ComputeOrderFlowImbalanceInRange(")
        spike_age = function_body(builder, "static bool ComputeTimeSinceLastSpikeInRange(")
        self.assertIn("first = end - 127;", ofi)
        self.assertIn("first = end - 255;", spike_age)
        self.assertIn("i <= end", ofi)
        self.assertIn("i <= end", spike_age)
        self.assertNotIn("ArrayRemove(", ofi)
        self.assertNotIn("ArrayRemove(", spike_age)

    def test_historical_tick_features_wait_for_transient_history_synchronization(self) -> None:
        builder = (ROOT / "Core/AI/AIFeatureVectorBuilder.mqh").read_text(encoding="utf-8")
        ready = function_body(builder, "static int CopyTicksRangeReady(")
        live = function_body(builder, "static bool BuildNNFeatureVectorAtTime(")
        self.assertIn("CopyTicksRange(symbol, ticks, COPY_TICKS_ALL, fromMs, toMs)", ready)
        self.assertIn("GetTickCount64()", ready)
        self.assertIn("Sleep(250);", ready)
        self.assertIn("error != 4403", ready)
        self.assertIn("CopyTicksRangeReady(symbol, ticks, fromMs, featureTimeMs)", live)
        self.assertEqual(live.count("CopyTicksRangeReady("), 1)

    def test_historical_tick_features_are_bounded_to_the_exported_bar(self) -> None:
        builder = (ROOT / "Core/AI/AIFeatureVectorBuilder.mqh").read_text(encoding="utf-8")
        historical = function_body(
            builder, "static bool BuildNNFeatureVectorAtTimeFromTicks("
        )
        self.assertIn(
            "featureTimeMs - (long)PeriodSeconds(timeframe) * 1000", historical
        )
        self.assertIn("LowerBoundTick(ticks, fromMs)", historical)
        self.assertIn("UpperBoundTick(ticks, featureTimeMs)", historical)
        self.assertIn("ComputeOrderFlowImbalanceInRange(ticks, start, end, ofi)", historical)
        self.assertIn("ComputeTimeSinceLastSpikeInRange(symbol, ticks, start, end, spikeAge)", historical)
        self.assertIn("features[55]", historical)
        self.assertIn("features[56]", historical)
        self.assertIn("ticksReady", historical)
        self.assertNotIn("ComputeOrderFlowImbalance(symbol, 128)", historical)
        self.assertNotIn("ComputeTimeSinceLastSpikeNormalized(symbol, 256)", historical)

    def test_exporter_tick_cache_entry_point_is_public(self) -> None:
        builder = (ROOT / "Core/AI/AIFeatureVectorBuilder.mqh").read_text(encoding="utf-8")
        for signature in (
            "static int CopyTicksRangeReady(",
            "static bool BuildNNFeatureVectorAtTimeFromTicks(",
        ):
            definition = builder.index(signature)
            self.assertGreater(
                builder.rfind("public:", 0, definition),
                builder.rfind("private:", 0, definition),
                signature,
            )

    def test_exporter_reuses_one_daily_tick_snapshot_for_all_bar_features(self) -> None:
        builder = (ROOT / "Core/AI/AIFeatureVectorBuilder.mqh").read_text(encoding="utf-8")
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        chunk = function_body(exporter, "bool ExportChunk(")
        cached = function_body(
            builder, "static bool BuildNNFeatureVectorAtTimeFromTicks("
        )
        live = function_body(builder, "static bool BuildNNFeatureVectorAtTime(")
        self.assertIn("rates[i].time - rates[i].time % 86400", chunk)
        self.assertIn(
            "CopyTicksRangeReady(\n                symbol, dayTicks, dayFromMs, dayToMs", chunk
        )
        self.assertIn(
            "BuildNNFeatureVectorAtTimeFromTicks(\n                symbol, InpExportTimeframe, features, shift,",
            chunk,
        )
        self.assertNotIn("CAIFeatureVectorBuilder::BuildNNFeatureVectorAtTime(", chunk)
        self.assertNotIn("CopyTicksRangeReady(", cached)
        self.assertIn("LowerBoundTick(", cached)
        self.assertIn("UpperBoundTick(", cached)
        self.assertEqual(live.count("CopyTicksRangeReady("), 1)
        self.assertIn("BuildNNFeatureVectorAtTimeFromTicks(", live)

    def test_exporter_releases_its_indicator_singleton_after_final_status(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        start = function_body(exporter, "void OnStart(")
        self.assertGreater(
            start.index("[TRAIN-EXPORT] finished status="),
            start.index("WriteManifest(status, toDate);"),
        )
        self.assertIn("CIndicatorManager::DestroyInstance();", start)
        self.assertGreater(
            start.index("CIndicatorManager::DestroyInstance();"),
            start.index("[TRAIN-EXPORT] finished status="),
        )

    def test_exporter_bounds_broker_history_waits(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        wait = function_body(exporter, "bool WaitForRates(")
        startup = function_body(exporter, "void OnStart(")
        self.assertIn("input int             InpHistoryWaitMs", exporter)
        self.assertIn("GetTickCount64() + (ulong)InpHistoryWaitMs", wait)
        self.assertIn("InpHistoryWaitMs < 1000", startup)
        self.assertIn("InpHistoryWaitMs > 60000", startup)

    def test_exporter_waits_for_broker_history_before_indexing_rates(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        wait = function_body(exporter, "bool WaitForRates(")
        chunk = function_body(exporter, "bool ExportChunk(")
        self.assertIn("CopyRates(symbol, InpExportTimeframe, from, to, rates)", wait)
        self.assertIn("TerminalInfoInteger(TERMINAL_CONNECTED)", wait)
        self.assertIn("error == 4401", wait)
        self.assertIn("WaitForRates(symbol, copyStart, chunkEnd, rates)", chunk)
        self.assertLess(chunk.index("WaitForRates(symbol, copyStart, chunkEnd, rates)"), chunk.index("for(int i = 0; i < copied; i++)"))

    def test_exporter_opens_and_closes_a_symbol_chart_to_synchronize_history(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        startup = function_body(exporter, "void OnStart(")
        self.assertIn("long historyChart = ChartOpen(symbol, InpExportTimeframe);", startup)
        self.assertIn("if(historyChart <= 0)", startup)
        self.assertIn("ChartClose(historyChart);", startup)
        self.assertLess(
            startup.index("long historyChart = ChartOpen(symbol, InpExportTimeframe);"),
            startup.index("for(int chunkIndex = chunkCount - 1;"),
        )
        self.assertGreater(
            startup.index("ChartClose(historyChart);"),
            startup.index("for(int chunkIndex = chunkCount - 1;"),
        )

    def test_exporter_round_robins_newest_chunks_across_the_full_universe(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        startup = function_body(exporter, "void OnStart(")
        self.assertIn("for(int chunkIndex = chunkCount - 1; chunkIndex >= 0", startup)
        self.assertIn("for(int symbolIndex = 0; symbolIndex < symbolCount", startup)
        self.assertLess(
            startup.index("for(int chunkIndex = chunkCount - 1;"),
            startup.index("for(int symbolIndex = 0; symbolIndex < symbolCount",
                          startup.index("for(int chunkIndex = chunkCount - 1;")),
        )
        self.assertLess(
            startup.index("for(int symbolIndex = 0; symbolIndex < symbolCount",
                          startup.index("for(int chunkIndex = chunkCount - 1;")),
            startup.index("if(ExportChunk(symbol, chunkStart, chunkEnd, toDate,"),
        )

    def test_exporter_uses_the_returned_rate_array_size_as_its_loop_bound(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        chunk = function_body(exporter, "bool ExportChunk(")
        self.assertIn("copied = ArraySize(rates);", chunk)
        self.assertLess(
            chunk.index("copied = ArraySize(rates);"),
            chunk.index("for(int i = 0; i < copied; i++)"),
        )

    def test_exporter_reports_returned_rate_timestamps_and_window_membership(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        chunk = function_body(exporter, "bool ExportChunk(")
        self.assertIn("int windowRates = 0;", chunk)
        self.assertIn("windowRates++;", chunk)
        self.assertIn("copied=%d window=%d", chunk)
        self.assertIn("rates[0].time", chunk)
        self.assertIn("rates[copied - 1].time", chunk)

    def test_exporter_rejects_chunks_with_unavailable_native_rows(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        chunk = function_body(exporter, "bool ExportChunk(")
        self.assertIn("int skippedRows = 0;", chunk)
        self.assertIn("skippedRows++;", chunk)
        self.assertIn("if(rows == 0 || skippedRows > 0 || g_budgetLimited)", chunk)
        self.assertIn("FileDelete(tempPath);", chunk)

    def test_exporter_accounts_exact_csv_bytes_when_a_chunk_is_discarded(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        chunk = function_body(exporter, "bool ExportChunk(")
        self.assertIn("g_datasetBytes += chunkBytes;", chunk)
        self.assertIn("ulong lineBytes = (ulong)StringLen(line);", chunk)
        self.assertIn("ulong chunkBytes = (ulong)StringLen(header);", chunk)
        self.assertIn("chunkBytes += lineBytes;", chunk)
        self.assertIn("g_datasetBytes -= chunkBytes;", chunk)

    def test_exporter_runs_as_a_script_and_uses_supported_directory_enumeration(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        self.assertIn("void OnStart()", exporter)
        self.assertNotIn("int OnInit()", exporter)
        self.assertNotIn("void OnDeinit(", exporter)
        directory_bytes = function_body(exporter, "ulong DirectoryBytes(")
        self.assertIn('FileFindFirst(directory + "\\\\*", name, 0)', directory_bytes)
        self.assertIn('FileFindNext(searchHandle, name)', directory_bytes)
        self.assertIn("TryFileBytes(directory + \"\\\\\" + name, entrySize)", directory_bytes)
        file_bytes = function_body(exporter, "bool TryFileBytes(")
        self.assertIn("FileOpen(path, FILE_READ | FILE_BIN)", file_bytes)
        self.assertIn("FileSize(handle)", file_bytes)
        self.assertIn("FileClose(handle)", file_bytes)

    def test_exporter_manifest_tracks_requested_missing_no_row_and_incomplete_symbols(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        manifest = function_body(exporter, "void WriteManifest(")
        self.assertIn('\\"symbols_requested\\":[%s]', manifest)
        self.assertIn('\\"symbols_missing\\":[%s]', manifest)
        self.assertIn('\\"symbols_without_rows\\":[%s]', manifest)
        self.assertIn('\\"symbols_incomplete\\":[%s]', manifest)
        startup = function_body(exporter, "void OnStart(")
        self.assertIn("g_requestedSymbols", startup)
        self.assertIn("g_symbolHasRows[symbolIndex]", startup)
        self.assertIn("g_symbolIncomplete[symbolIndex]", startup)
        self.assertIn("g_noRowSymbols", startup)
        self.assertIn("g_incompleteSymbols", startup)
        self.assertIn("ArraySize(g_missingSymbols) == 0", startup)
        self.assertIn("ArraySize(g_noRowSymbols) == 0", startup)
        self.assertIn("ArraySize(g_incompleteSymbols) == 0", startup)

    def test_exporter_manifest_replaces_prior_manifest_bytes_in_the_budget(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        manifest = function_body(exporter, "void WriteManifest(")
        self.assertIn("previousManifestBytes", manifest)
        self.assertIn("previousTempBytes", manifest)
        self.assertIn("g_datasetBytes -= previousManifestBytes;", manifest)
        self.assertIn("g_datasetBytes -= previousTempBytes;", manifest)
        self.assertIn("g_datasetBytes += manifestBytes;", manifest)

    def test_exporter_resume_accepts_metadata_fields_at_offset_zero(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        resume = function_body(exporter, "bool MetadataMatchesCsv(")
        self.assertIn('int schemaAt = StringFind(metadata, "\\"schema_version\\":1");', resume)
        self.assertIn("if(schemaAt < 0 || featureAt < 0", resume)
        self.assertNotIn('StringFind(metadata, "\\"schema_version\\":1") > 0', resume)

    def test_exporter_resume_verifies_checksum_bytes_rows_and_contract_fields(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        resume = function_body(exporter, "bool MetadataMatchesCsv(")
        self.assertIn("FileFnv1a64(csvPath", resume)
        self.assertIn("csvLines - 1", resume)
        self.assertIn(r'\"bytes\":', resume)
        self.assertIn(r'\"rows\":', resume)
        self.assertIn(r'\"checksum\":', resume)
        self.assertIn(r'\"tick_features\":\"bar-bounded\"', resume)
        self.assertIn("int signatureAt = StringFind(metadata, signatureField);", resume)
        self.assertIn("signatureAt < 0", resume)
        self.assertIn("legacySignatureAt < 0", resume)
        self.assertIn("chunkStartAt < 0", resume)
        self.assertIn("chunkEndAt < 0", resume)

    def test_exporter_resume_accepts_legacy_v3_only_without_partial_exact_times(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        resume = function_body(exporter, "bool MetadataMatchesCsv(")
        self.assertIn("legacyScheduleAccepted", resume)
        self.assertIn("legacySignatureAt >= 0 && chunkStartAt < 0 && chunkEndAt < 0", resume)
        self.assertIn("!legacyScheduleAccepted", resume)
        self.assertIn("(signatureAt < 0 && legacySignatureAt < 0)", resume)

    def test_exporter_cap_uses_checked_remaining_byte_arithmetic(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        startup = function_body(exporter, "void OnStart(")
        chunk = function_body(exporter, "bool ExportChunk(")
        self.assertIn("#define NATIVE70_HARD_MAX_DATASET_BYTES 40000000000", exporter)
        self.assertIn("InpMaxDatasetBytes > NATIVE70_HARD_MAX_DATASET_BYTES", startup)
        self.assertIn("ulong RemainingDatasetBytes()", exporter)
        self.assertIn("RemainingDatasetBytes()", chunk)
        self.assertNotIn("InpMaxDatasetBytes - EXPORT_OVERHEAD_RESERVE - g_datasetBytes", exporter)

    def test_exporter_discards_budget_truncated_chunks(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        chunk = function_body(exporter, "bool ExportChunk(")
        self.assertIn("if(rows == 0 || skippedRows > 0 || g_budgetLimited)", chunk)

    def test_exporter_initializes_the_full_universe_before_budgeted_export(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        startup = function_body(exporter, "void OnStart(")
        initialization = startup[
            startup.index("ArrayResize(g_requestedSymbols"):
            startup.index("int exportedSymbols")
        ]
        self.assertIn(
            "g_requestedSymbols[symbolIndex] = TrimString(rawSymbols[symbolIndex]);",
            initialization,
        )
        self.assertLess(
            startup.index("g_requestedSymbols[symbolIndex] = TrimString(rawSymbols[symbolIndex]);"),
            startup.index("for(int symbolIndex = 0; symbolIndex < symbolCount && !g_budgetLimited"),
        )

    def test_exporter_manifest_marks_budget_unvisited_symbols_without_rows(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        startup = function_body(exporter, "void OnStart(")
        self.assertIn("ArrayResize(g_symbolVisited, symbolCount);", startup)
        self.assertIn("ArrayInitialize(g_symbolVisited, false);", startup)
        self.assertIn("g_symbolVisited[symbolIndex] = true;", startup)
        branch_at = startup.index("if(g_budgetLimited && !g_symbolVisited[symbolIndex])")
        branch = startup[branch_at:startup.index("if(g_symbolHasRows[symbolIndex])", branch_at)]
        self.assertIn("g_noRowSymbols", branch)
        self.assertIn("continue;", branch)

    def test_exporter_uses_stable_nominal_end_for_open_ended_schedule(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        self.assertIn("datetime ResolveExportToDate()", exporter)
        resolver = function_body(exporter, "datetime ResolveExportToDate(")
        self.assertIn("if(InpToDate > 0)", resolver)
        self.assertIn("datetime now = TimeCurrent();", resolver)
        self.assertIn("(now - InpFromDate) / chunkSeconds", resolver)
        self.assertIn("return chunkStart + chunkSeconds - 1;", resolver)
        startup = function_body(exporter, "void OnStart(")
        self.assertIn("datetime toDate = ResolveExportToDate();", startup)

    def test_exporter_keeps_closed_bars_but_excludes_the_current_forming_bar(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        chunk = function_body(exporter, "bool ExportChunk(")
        self.assertIn("datetime currentBarStart = 0;", chunk)
        self.assertIn("if(InpToDate == 0)", chunk)
        self.assertIn("int periodSeconds = (int)PeriodSeconds(InpExportTimeframe);", chunk)
        self.assertIn("currentBarStart = TimeCurrent() - TimeCurrent() % periodSeconds;", chunk)
        self.assertIn("rates[i].time >= currentBarStart", chunk)

    def test_exporter_does_not_request_future_ticks_for_the_current_day(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        chunk = function_body(exporter, "bool ExportChunk(")
        self.assertIn("long dayToMs = ((long)tickDay + 86400) * 1000 - 1;", chunk)
        self.assertIn("if(InpToDate == 0 && tickDay == currentBarStart - currentBarStart % 86400)", chunk)
        self.assertIn("dayToMs = (long)currentBarStart * 1000 - 1;", chunk)

    def test_exporter_runs_without_an_inputs_dialog(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        self.assertNotIn("#property script_show_inputs", exporter)

    def test_chunks_publish_pending_metadata_before_the_csv_and_recover_crash_windows(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        chunk = function_body(exporter, "bool ExportChunk(")
        self.assertIn('string doneTempPath = donePath + ".tmp";', chunk)
        self.assertLess(
            chunk.index("FileOpen(doneTempPath"),
            chunk.index("FileMove(tempPath, 0, finalPath, FILE_REWRITE)"),
        )
        self.assertLess(
            chunk.index("FileMove(tempPath, 0, finalPath, FILE_REWRITE)"),
            chunk.index("FileMove(doneTempPath, 0, donePath, FILE_REWRITE)"),
        )
        self.assertIn("bool RecoverCompletedChunk(", exporter)
        self.assertIn("RecoverCompletedChunk(", chunk)
        self.assertIn("ValidateExportedCsv(", exporter)
        self.assertIn("BuildChunkMetadata(", exporter)

    def test_exporter_recovers_only_validated_orphan_csvs_and_pending_metadata(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        recover = function_body(exporter, "bool RecoverCompletedChunk(")
        self.assertIn("FileIsExist(doneTempPath)", recover)
        self.assertIn("MetadataMatchesCsv(", recover)
        self.assertIn("ValidateExportedCsv(", recover)
        self.assertIn("FileMove(doneTempPath, 0, donePath, FILE_REWRITE)", recover)
        self.assertIn("preserving invalid pending metadata", recover)
        chunk = function_body(exporter, "bool ExportChunk(")
        self.assertIn("if(FileIsExist(finalPath))", chunk)
        self.assertIn("!FileIsExist(donePath)", chunk)
        self.assertIn("RemoveStaleArtifact(tempPath);", chunk)
        self.assertIn("RemoveStaleArtifact(doneTempPath);", chunk)

    def test_exporter_binds_resume_to_exact_schedule_times_with_legacy_migration(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        startup = function_body(exporter, "void OnStart(")
        self.assertIn("TimeToString(chunkStart, TIME_DATE | TIME_MINUTES | TIME_SECONDS)", startup)
        self.assertIn("TimeToString(chunkEnd, TIME_DATE | TIME_MINUTES | TIME_SECONDS)", startup)
        self.assertIn("legacyChunkSignature", startup)
        resume = function_body(exporter, "bool CompletedChunkMatches(")
        self.assertIn("legacySignature", resume)
        self.assertIn("chunkStart", resume)
        self.assertIn("chunkEnd", resume)

    def test_exporter_rejects_obsolete_chunks_outside_the_declared_schedule(self) -> None:
        exporter = (ROOT / "TrainingDataExporter.mq5").read_text(encoding="utf-8")
        self.assertIn("bool ExistingChunksFitSchedule(", exporter)
        startup = function_body(exporter, "void OnStart(")
        self.assertIn("ExistingChunksFitSchedule(InpFromDate, toDate, InpChunkDays)", startup)
        self.assertIn("existing chunks fall outside the declared schedule", exporter)

    def test_sync_script_deploys_the_compiled_exporter_to_the_startup_script_directory(self) -> None:
        script = (ROOT / "sync_and_compile.ps1").read_text(encoding="utf-8")
        self.assertIn('Join-Path $MQL5Dir "Scripts\\TrainingDataExporter.ex5"', script)
        self.assertIn('Join-Path $EADst "TrainingDataExporter.ex5"', script)
        self.assertIn("TrainingDataExporter.mq5", script)


class InstrumentUniverseContractTests(unittest.TestCase):
    DEFAULT_SYMBOLS = (
        "Crash 1000 Index", "Boom 1000 Index",
        "Volatility 75 Index", "Volatility 10 (1s) Index",
        "Jump 10 Index", "Jump 25 Index",
        "Step Index", "Step Index 200",
        "EURUSD", "AUDUSD", "GBPUSD", "USDJPY", "GBPJPY",
    )

    def test_main_ea_defaults_to_the_requested_broker_native_symbols(self) -> None:
        inputs = (ROOT / "Core/Config/SharedEAInputs.mqh").read_text(encoding="utf-8")
        match = re.search(r'input\s+string\s+InpSymbolsToTrade\s*=\s*"([^"]*)"\s*;', inputs)
        self.assertIsNotNone(match)
        actual = tuple(symbol.strip() for symbol in match.group(1).split(","))
        self.assertEqual(actual, self.DEFAULT_SYMBOLS)

    def test_manual_registry_uses_suffix_free_names_for_every_default_symbol(self) -> None:
        registry = (ROOT / "Core/Utils/Instruments.mqh").read_text(encoding="utf-8")
        match = re.search(r"static\s+const\s+string\s+s_manualInstrumentList\[\]\s*=\s*\{(.*?)\};", registry, re.S)
        self.assertIsNotNone(match)
        symbols = re.findall(r'"([^"]+)"', match.group(1))
        self.assertTrue(symbols)
        self.assertFalse([symbol for symbol in symbols if symbol.endswith(".0")])
        self.assertTrue(set(self.DEFAULT_SYMBOLS).issubset(symbols))


class PythonBridgeAuthContractTests(unittest.TestCase):
    def test_bridge_token_reaches_http_headers_without_logging(self) -> None:
        inputs = (ROOT / 'Core/Config/SharedEAInputs.mqh').read_text(encoding='utf-8')
        config = (ROOT / 'Core/Orchestration/OrchestratorConfig.mqh').read_text(encoding='utf-8')
        orchestrator = (ROOT / 'Core/Orchestration/EAOrchestrator.mqh').read_text(encoding='utf-8')
        bridge = (ROOT / 'Core/Utils/PythonBridge.mqh').read_text(encoding='utf-8')
        transport = (ROOT / 'Core/Utils/PyBridgeTransport.mqh').read_text(encoding='utf-8')
        self.assertIn('InpPythonBridgeAuthToken = ""', inputs)
        self.assertIn('config.pythonBridgeAuthToken = InpPythonBridgeAuthToken', inputs)
        self.assertIn('pythonBridgeAuthToken = "";', config)
        self.assertIn('m_config.pythonBridgeReconnectBackoffMs,\n        m_config.pythonBridgeAuthToken', orchestrator)
        self.assertIn('m_transport.Configure(endpoint, mode, request_timeout_ms, authToken)', bridge)
        self.assertIn('m_authToken = authToken', transport)
        self.assertIn('if(m_authToken != "")\n      headers += "Authorization: Bearer " + m_authToken + "\\r\\n";', transport)
        self.assertIn('StringFind(authToken, "\\r") >= 0 || StringFind(authToken, "\\n") >= 0', transport)
        self.assertIn('m_authToken = "";', transport)
        self.assertNotIn('" + m_authToken + "', '\n'.join(
            line for line in transport.splitlines() if 'Log' in line or 'Print' in line
        ))


class StopModificationSafetyContractTests(unittest.TestCase):
    def setUp(self) -> None:
        self.manager = (ROOT / "Core/Trading/TradeManager.mqh").read_text(encoding="cp1252")
        self.lifecycle = (ROOT / "Core/Management/PositionLifecycleManager.mqh").read_text(encoding="cp1252")

    def test_raw_stop_loosening_is_rejected_before_broker_normalization(self) -> None:
        body = function_body(self.manager, "bool CTradeManager::ModifyPosition(")
        normalization = body.index("if(adjustedSL > 0)\n    {")
        guard = body.index("refused to loosen SL")
        self.assertLess(guard, normalization)
        self.assertNotIn("adjustedSL = currentSL;", body)

    def test_normalization_cannot_move_a_profit_protecting_stop_across_entry(self) -> None:
        body = function_body(self.manager, "bool CTradeManager::ModifyPosition(")
        self.assertIn("adjustedSL >= openPrice", body)
        self.assertIn("adjustedSL <= openPrice", body)
        self.assertIn("would cross entry", body)
        retry = body.index("retrySL = adjustedSL;")
        self.assertIn("adjustedSL >= openPrice && retrySL < openPrice", body[retry:])
        self.assertIn("adjustedSL <= openPrice && retrySL > openPrice", body[retry:])

    def test_normalized_stop_cannot_loosen_the_current_stop(self) -> None:
        body = function_body(self.manager, "bool CTradeManager::ModifyPosition(")
        final_normalization = body.rindex("adjustedSL = NormalizeDouble(adjustedSL, digits);")
        guard = body.index("refused normalized SL that would loosen")
        self.assertLess(final_normalization, guard)
        condition = body.rindex("bool normalizedLoosens", 0, guard)
        self.assertIn("adjustedSL < currentSL", body[condition:guard])
        self.assertIn("adjustedSL > currentSL", body[condition:guard])

    def test_breakeven_success_is_logged_only_after_confirmed_modification(self) -> None:
        body = function_body(self.manager, "bool CTradeManager::MoveToBreakeven(")
        self.assertIn("bool modified = ModifyPosition(ticket, newSL, currentTP);", body)
        self.assertLess(body.index("bool modified ="), body.index("[BE-APPLIED]"))
        self.assertIn("if(!modified) return false;", body)
        lifecycle = function_body(self.lifecycle, "void ManageBreakevenAndTrailing(")
        for call in ("m_tradeManager.ModifyPosition(ticket, newSL, PositionGetDouble(POSITION_TP));",):
            self.assertNotIn(call + "\n                        PrintFormat", lifecycle)
        self.assertIn("if(m_tradeManager.ModifyPosition(ticket, newSL, PositionGetDouble(POSITION_TP)))", lifecycle)


class ExecutionReasonContractTests(unittest.TestCase):
    def setUp(self) -> None:
        self.executor = (ROOT / "Core/Orchestration/TradeExecutor.mqh").read_text(encoding="utf-8")
        self.manager = (ROOT / "Core/Trading/TradeManager.mqh").read_text(encoding="cp1252")
        self.spike_executor = (ROOT / "Core/Scalp/SpikeHunterExecutor.mqh").read_text(encoding="utf-8")

    def test_spike_failure_log_preserves_the_shared_receipt_note(self) -> None:
        body = function_body(self.spike_executor, "bool OpenSpikeTrade(")
        self.assertIn("receipt.note", body)
        self.assertLess(body.index("string failureReason"), body.index("[SPIKE-HUNT-TRADE-FAILED]"))

    def test_pre_submission_rejection_preserves_the_receipt_note(self) -> None:
        body = function_body(self.executor, "SExecutionResult Execute(")
        self.assertIn("m_tradeManager.WasLastSubmissionAttempted()", body)
        self.assertIn("receipt.note != \"\"", body)
        self.assertIn("result.reason = receipt.note;", body)

    def test_broker_failures_still_use_the_broker_retcode_description(self) -> None:
        body = function_body(self.executor, "SExecutionResult Execute(")
        self.assertIn("result.reason = GetTradeErrorDescription(receipt.retcode);", body)
        self.assertIn("result.reason = receipt.note;", body)
        self.assertLess(body.index("result.reason = receipt.note;"),
                        body.index("bool submissionUncertain"))


class SpikeTickFeedContractTests(unittest.TestCase):
    def setUp(self) -> None:
        self.orchestrator = (ROOT / "Core/Orchestration/EAOrchestrator.mqh").read_text(encoding="cp1252")
        self.engine = (ROOT / "Core/Scalp/SpikeHunterEngine.mqh").read_text(encoding="utf-8")
        self.detector = (ROOT / "Core/Scalp/SpikeHunterDetector.mqh").read_text(encoding="cp1252")
        self.spike_executor = (ROOT / "Core/Scalp/SpikeHunterExecutor.mqh").read_text(encoding="utf-8")
        self.manager = (ROOT / "Core/Trading/TradeManager.mqh").read_text(encoding="cp1252")
        self.trade_types = (ROOT / "Core/Trading/TradeTypes.mqh").read_text(encoding="utf-8")

    def test_position_sizer_is_initialized_before_consumers_are_wired(self) -> None:
        self.assertIn("if(!m_positionSizer.Initialize(sizingParams))", self.orchestrator)
        self.assertIn("return false;", self.orchestrator[self.orchestrator.index("if(!m_positionSizer.Initialize(sizingParams))"):][:300])
        self.assertNotIn("m_positionSizer.SetParameters(sizingParams)", self.orchestrator)

    def test_confirmed_spike_is_debounced_before_logging_or_execution(self) -> None:
        engine = function_body(self.engine, "bool ProcessTick(")
        guard = engine.index("IsSymbolInSpikeCooldown(symbol, m_config.spikeCooldownForLongTermMs)")
        self.assertIn("return false;", engine[guard:guard + 160])
        self.assertLess(guard, engine.index("m_detector.MarkSpikeDetected(idx);"))
        self.assertLess(guard, engine.index("m_detector.LogSpikeDetected(idx, dirStr);"))
        self.assertLess(guard, engine.index("return OpenSpikeTrade(idx, direction);"))

    def test_failed_spike_attempt_arms_the_shared_retry_cooldown(self) -> None:
        executor = function_body(self.spike_executor, "bool CanOpenSpikeTrade(")
        self.assertIn("GetLastSpikeTradeAttemptTime(idx)", executor)
        self.assertIn("GetEffectiveCooldownMs(idx)", executor)
        opening = function_body(self.spike_executor, "bool OpenSpikeTrade(")
        self.assertIn("m_detector.MarkSpikeTradeAttempted(idx);", opening)
        self.assertLess(opening.index("m_detector.MarkSpikeTradeAttempted(idx);"),
                        opening.index("if(atr <= 0.0)"))

    def test_failed_push_alert_still_advances_the_throttle(self) -> None:
        alerts = (ROOT / "Core/Scalp/SpikeHunterAlerts.mqh").read_text(encoding="utf-8")
        body = function_body(alerts, "void SendThrottledAlert(")
        self.assertLess(body.index("m_lastPushAlertTick = now;"), body.index("if(SendNotification(message))"))
        self.assertNotIn("m_lastPushAlertTick = now;", body[body.index("if(SendNotification(message))"):])

    def test_spike_startup_seeds_past_the_existing_broker_tick(self) -> None:
        self.assertIn("ArrayInitialize(m_spikeTickCursors, 0);", self.orchestrator)
        self.assertIn("ArrayInitialize(m_spikeTickCursorCounts, 0);", self.orchestrator)
        self.assertIn("if(SymbolInfoTick(m_enterpriseManagerSymbols[i], latestTick))", self.orchestrator)
        self.assertIn("m_spikeTickCursors[i] = (ulong)latestTick.time_msc;", self.orchestrator)
        self.assertNotIn("ArrayInitialize(m_spikeTickCursors, -1);", self.orchestrator)

    def test_startup_seeds_the_entire_latest_millisecond_group(self) -> None:
        self.assertIn("MqlTick startupTicks[];", self.orchestrator)
        self.assertIn("(ulong)startupTicks[startupIdx].time_msc != (ulong)latestTick.time_msc", self.orchestrator)
        self.assertIn("m_spikeTickCursorCounts[i] = latestTickCount;", self.orchestrator)

    def test_spike_feed_replays_only_new_real_broker_ticks(self) -> None:
        feed = function_body(self.orchestrator, "void ProcessSpikeHunterTickFeed(")
        self.assertIn("CopyTicks(", feed)
        self.assertIn("m_spikeTickCursorCounts[si]", feed)
        self.assertIn("ulong tickTimeMs = (ulong)tick.time_msc;", feed)
        self.assertIn("tickTimeMs == m_spikeTickCursors[si] && i < m_spikeTickCursorCounts[si]", feed)
        self.assertIn("m_spikeTickCursors[si] = tickTimeMs;", feed)
        self.assertIn("m_spikeTickCursorCounts[si] = i + 1;", feed)
        self.assertIn("m_spikeHunter.ProcessTick(symbol, tick.bid, tick.ask, tick.time)", feed)
        self.assertNotIn("SymbolInfoTick(", feed)
        self.assertIn("ProcessSpikeHunterTickFeed();", function_body(self.orchestrator, "void ProcessTickSafetyLoop("))

    def test_saturated_same_millisecond_window_cannot_wedge_the_cursor(self) -> None:
        feed = function_body(self.orchestrator, "void ProcessSpikeHunterTickFeed(")
        self.assertIn("(ulong)ticks[copied - 1].time_msc == m_spikeTickCursors[si]", feed)
        self.assertIn("m_spikeTickCursorCounts[si] = MathMin(m_spikeTickCursorCounts[si], copied);", feed)
        self.assertIn("tickTimeMs == m_spikeTickCursors[si] && i < m_spikeTickCursorCounts[si]", feed)
        self.assertIn("if(tickTimeMs > m_spikeTickCursors[si])", feed)

    def test_uncertainty_is_cleared_before_every_spike_tick(self) -> None:
        engine = function_body(self.engine, "bool ProcessTick(")
        self.assertIn("m_executor.ClearLastSubmissionUncertain();", engine)
        self.assertLess(engine.index("m_executor.ClearLastSubmissionUncertain();"),
                        engine.index("int idx = FindSymbolIndex(symbol);"))
        self.assertIn("void ClearLastSubmissionUncertain()", self.spike_executor)

    def test_spike_feed_drops_stale_ticks_but_advances_the_cursor(self) -> None:
        feed = function_body(self.orchestrator, "void ProcessSpikeHunterTickFeed(")
        self.assertIn("maxStaleTickAgeSec", feed)
        self.assertIn("datetime now = TimeGMT() + m_spikeBrokerUtcOffsetSec;", feed)
        self.assertNotIn("datetime now = TimeCurrent();", feed)
        self.assertIn("m_spikeBrokerUtcOffsetSec = TimeCurrent() - TimeGMT();", self.orchestrator)
        self.assertIn("tick.time < now - maxStaleTickAgeSec", feed)
        self.assertLess(feed.index("m_spikeTickCursors[si] = tickTimeMs;"),
                        feed.index("tick.time < now - maxStaleTickAgeSec"))
        self.assertLess(feed.index("tick.time < now - maxStaleTickAgeSec"),
                        feed.index("m_spikeHunter.ProcessTick("))

    def test_unconfirmed_spike_submission_stops_the_send_budget(self) -> None:
        feed = function_body(self.orchestrator, "void ProcessSpikeHunterTickFeed(")
        self.assertIn("m_spikeHunter.WasLastSubmissionUncertain()", feed)
        self.assertIn("if(result || m_spikeHunter.WasLastSubmissionUncertain() ||", feed)
        self.assertIn("m_lastTradeTime = now;", feed)
        self.assertNotIn("m_lastTradeTime = TimeCurrent();", feed)
        self.assertLess(feed.index("m_lastTradeTime = now;"),
                        feed.index("entriesAllowed = false;"))
        self.assertIn("bool WasLastSubmissionUncertain() const", self.engine)
        self.assertIn("WasLastSubmissionUncertain()", self.spike_executor)
        self.assertIn("bool WasLastSubmissionUncertain() const", self.manager)
        self.assertIn("bool submissionUncertain;", self.trade_types)
        self.assertIn("submissionUncertain = false;", self.trade_types)
        execute = function_body(self.manager, "bool CTradeManager::ExecuteMarketOrder(")
        self.assertIn("m_lastExecutionReceipt.submissionUncertain = true;", execute)
        uncertain = execute[execute.index("if(submissionUncertain)"):]
        self.assertIn("m_lastExecutionReceipt.submissionUncertain = true;", uncertain)
        self.assertLess(uncertain.index("m_lastExecutionReceipt.submissionUncertain = true;"),
                        uncertain.index("break;"))
        unconfirmed = execute[execute.index("if(!executionConfirmed && !m_lastExecutionReceipt.accepted)"):]
        self.assertIn("m_lastExecutionReceipt.submissionUncertain = true;", unconfirmed)
        self.assertLess(unconfirmed.index("m_lastExecutionReceipt.submissionUncertain = true;"),
                        unconfirmed.index("break;"))

    def test_rejected_broker_submission_consumes_the_one_send_budget(self) -> None:
        feed = function_body(self.orchestrator, "void ProcessSpikeHunterTickFeed(")
        self.assertIn("m_spikeHunter.WasLastSubmissionAttempted()", feed)
        self.assertIn("if(result || m_spikeHunter.WasLastSubmissionUncertain() ||",
                      feed)
        engine = function_body(self.engine, "bool ProcessTick(")
        self.assertIn("m_executor.ClearLastSubmissionAttempted();", engine)
        self.assertIn("bool WasLastSubmissionAttempted() const", self.engine)
        executor = function_body(self.spike_executor, "bool OpenSpikeTrade(")
        self.assertIn("m_lastSubmissionAttempted = m_tradeManager.WasLastSubmissionAttempted();", executor)
        self.assertIn("bool WasLastSubmissionAttempted() const", self.spike_executor)

    def test_engine_status_requires_a_ready_symbol_feed(self) -> None:
        self.assertIn("m_spikeFeedReady", self.orchestrator)
        self.assertIn("m_spikeFeedSymbolCount > 0", self.orchestrator)
        feed = function_body(self.orchestrator, "void ProcessSpikeHunterTickFeed(")
        self.assertIn("!m_spikeFeedReady", feed)
        self.assertIn("SPIKE-HUNT (initialization or symbol registration failed)", self.orchestrator)

    def test_detector_measures_rate_and_direction_on_broker_tick_time(self) -> None:
        engine = function_body(self.engine, "bool ProcessTick(")
        self.assertIn("return OpenSpikeTrade(idx, direction);", engine)
        self.assertIn("UpdateTickVelocity(idx, tickTime);", engine)
        self.assertIn("UpdateDirectionAccumulation(idx, bid, tickTime);", engine)
        velocity = function_body(self.detector, "void UpdateTickVelocity(")
        direction = function_body(self.detector, "void UpdateDirectionAccumulation(")
        self.assertIn("datetime now = tickTime;", velocity)
        self.assertIn("datetime now = tickTime;", direction)
        self.assertNotIn("datetime now = TimeCurrent();", velocity)
        self.assertNotIn("datetime now = TimeCurrent();", direction)

    def test_spike_entries_obey_the_shared_new_entry_gates(self) -> None:
        feed = function_body(self.orchestrator, "void ProcessSpikeHunterTickFeed(")
        for gate in ("TERMINAL_TRADE_ALLOWED", "MQL_TRADE_ALLOWED",
                     "IsEmergencyCloseRequested()", "HasUnprotectedPositions()",
                     "m_spikeMonitor.IsPaused()", "m_profitGuard.IsTradingHalted()",
                     "m_basketEquityStop.IsHaltActive()", "m_config.maxPositionsTotal",
                     "m_config.minSecondsBetweenTrades"):
            self.assertIn(gate, feed)

    def test_blocked_feed_advances_cursors_without_replaying_a_stale_burst(self) -> None:
        feed = function_body(self.orchestrator, "void ProcessSpikeHunterTickFeed(")
        self.assertIn("bool entriesAllowed =", feed)
        self.assertIn("m_spikeTickCursors[si] = tickTimeMs;", feed)
        self.assertLess(feed.index("m_spikeTickCursors[si] = tickTimeMs;"),
                        feed.index("if(!entriesAllowed)"))
        self.assertIn("continue;", feed[feed.index("if(!entriesAllowed)"):])

    def test_spike_feed_sends_at_most_one_entry_per_poll(self) -> None:
        feed = function_body(self.orchestrator, "void ProcessSpikeHunterTickFeed(")
        self.assertIn("bool result = m_spikeHunter.ProcessTick(symbol, tick.bid, tick.ask, tick.time);", feed)
        self.assertIn("if(result || m_spikeHunter.WasLastSubmissionUncertain() ||", feed)
        self.assertIn("m_lastTradeTime = now;", feed)
        self.assertNotIn("m_lastTradeTime = TimeCurrent();", feed)
        self.assertIn("entriesAllowed = false;", feed)


class DashboardSnapshotContractTests(unittest.TestCase):
    def setUp(self) -> None:
        self.orchestrator = (ROOT / "Core/Orchestration/EAOrchestrator.mqh").read_text(encoding="cp1252")
        self.protocol = (ROOT / "Core/Utils/DashBridgeProtocol.mqh").read_text(encoding="utf-8")
        self.panels = (ROOT / "Core/Utils/DashBridgePanels.mqh").read_text(encoding="utf-8")
        self.heartbeat = (ROOT / "Core/Orchestration/HeartbeatTelemetry.mqh").read_text(encoding="utf-8")
        self.neural = (ROOT / "AIModules/NeuralNetworkStrategy.mqh").read_text(encoding="cp1252")
        self.meta = (ROOT / "AIModules/MetaLabeler.mqh").read_text(encoding="utf-8")

    def test_dashboard_push_injects_live_owner_snapshots(self) -> None:
        body = function_body(self.orchestrator, "void PublishDashboardSnapshot(")
        self.assertIn("m_heartbeat.GetScansAttempted()", body)
        self.assertIn("m_heartbeat.GetSignalsGenerated()", body)
        self.assertIn("m_heartbeat.GetSignalsValidated()", body)
        self.assertIn("m_tradeManager.GetFilledOrders()", body)
        self.assertIn("m_heartbeat.GetSyntheticSpikeEvents()", body)
        self.assertIn("m_unifiedRiskManager.GetSnapshot()", body)
        self.assertIn("m_performanceAnalytics.GetPerformanceMetrics()", body)
        self.assertIn("m_pythonBridge.GetHealthStatus()", body)
        self.assertIn("bridgeStatus.version.version", body)
        self.assertIn("metrics.winRate / 100.0", body)
        self.assertLess(body.index("SetHeartbeatCounters("), body.index("SetRiskData("))
        self.assertLess(body.index("SetRiskData("), body.index("SetPerformanceData("))

    def test_dashboard_push_is_throttled_without_shutdown_request(self) -> None:
        body = function_body(self.orchestrator, "void OnTimer(")
        self.assertIn("PublishDashboardSnapshot();", body)
        self.assertIn("m_dashboardBridge.PushState();", body)
        self.assertIn("m_lastPush = now;", body)
        self.assertLess(body.index("m_dashboardBridge.PushState();"), body.index("m_lastPush = now;"))
        self.assertLess(body.index("if(!m_shuttingDown)"), body.index("m_dashboardBridge.PushState();"))

    def test_execution_strategy_consensus_and_scalp_sections_are_runtime_data(self) -> None:
        self.assertIn("SetRuntimeData(", self.protocol)
        self.assertIn("protocolData.BuildStrategiesJson()", self.panels)
        self.assertIn("protocolData.BuildConsensusJson()", self.panels)
        self.assertIn("protocolData.BuildScalpJson()", self.panels)
        self.assertIn(r'\"execution_mode\":', self.protocol)
        self.assertIn('CDashBridgeJson::EscapeJsonString(m_executionMode)', self.protocol)
        self.assertNotIn('return "\\"strategies\\":[]"', self.protocol)
        self.assertNotIn('return "\\"scalp\\":{\\"available\\":false}"', self.panels)
        self.assertNotIn('"execution_mode":"LIVE_SEND"', self.panels)

    def test_ai_schema_matches_frontend_and_uses_real_getters(self) -> None:
        for key in (r'\"neural_net\":{', r'\"labels_resolved\":', r'\"training_steps\":',
                    r'\"conformal_quantile\":', r'\"meta_labeler\":{', r'\"early_stop_patience\":',
                    r'\"recent_win_rate\":', r'\"trend_prob\":', r'\"range_prob\":',
                    r'\"volatile_prob\":', r'\"spike_prob\":'):
            self.assertIn(key, self.protocol)
        for obsolete in (r'\"nn\":{', r'\"conformal_q\":', r'\"early_stop\":', r'\"avg_conf\":'):
            self.assertNotIn(obsolete, self.protocol)
        reset = function_body(self.protocol, "void CDashBridgeProtocol::Reset(")
        self.assertNotIn("m_aiRegimeTrend = 0.25;", reset)
        self.assertNotIn("m_aiMetaWinRate = 0.5;", reset)
        self.assertNotIn("m_aiMetaFeatures = 65;", reset)
        self.assertIn("GetCachedNeuralSignal(", self.neural)
        self.assertIn("GetTradeLinkedLabels() const", self.neural)
        self.assertIn("GetNormalizationReady() const", self.neural)
        self.assertIn("GetFeatureCount() const", self.neural)
        self.assertIn("GetConformalAlpha() const", self.neural)
        self.assertIn("GetEarlyStoppingPatience() const", self.meta)
        self.assertIn("GetTrainCooldown() const", self.meta)
        self.assertIn("GetSamplesSinceLastTrain() const", self.meta)
        self.assertIn("GetRecentOutcomeCount() const", self.meta)

    def test_ai_view_does_not_dereference_an_unpublished_adapter(self) -> None:
        view = (ROOT / "Dashboard/client/src/views/AI.tsx").read_text(encoding="utf-8")
        types = (ROOT / "Dashboard/client/src/types/ea-state.ts").read_text(encoding="utf-8")
        self.assertNotIn("state.ai.nn", view)
        self.assertIn("nn?: EAAIAdapter;", types)

    def test_trades_opened_counts_confirmed_execution_fills(self) -> None:
        body = function_body(self.orchestrator, "void PublishDashboardSnapshot(")
        self.assertIn("m_tradeManager.GetFilledOrders()", body)
        self.assertIn("(ulong)m_tradeManager.GetFilledOrders()", body)
        setter = body[body.index("SetHeartbeatCounters("):]
        self.assertNotIn("GetSignalsSent()", setter[:setter.index(");")])

    def test_heartbeat_counters_preserve_ulong_owners(self) -> None:
        bridge = (ROOT / "Core/Utils/DashboardBridge.mqh").read_text(encoding="utf-8")
        health = (ROOT / "Core/Utils/DashBridgeHealth.mqh").read_text(encoding="utf-8")
        self.assertIn("SetHeartbeatCounters(ulong scans", bridge)
        self.assertIn("SetHeartbeatCounters(ulong scans", health)
        for getter in ("GetScansAttempted", "GetSignalsGenerated", "GetSignalsValidated",
                       "GetSyntheticSpikeEvents"):
            self.assertIn(f"ulong {getter}() const", self.heartbeat)
        # Signals sent has no external reader, so it has no getter: Emit hands the field over itself.
        self.assertIn("ulong m_signalsSent;", self.heartbeat)
        emit = function_body(self.heartbeat, "void Emit(")
        self.assertIn("m_signalsGenerated, m_signalsValidated, m_signalsSent,", emit)
        diagnostics = (ROOT / "Core/Management/DiagnosticsManager.mqh").read_text(encoding="utf-8")
        self.assertIn("ulong m_hbSignalsSent;", diagnostics)
        self.assertIn("ulong sigGenerated, ulong sigValidated, ulong sigSent,", diagnostics)

    def test_frontend_handles_effective_mode_and_not_applicable_margin(self) -> None:
        overview = (ROOT / "Dashboard/client/src/views/Overview.tsx").read_text(encoding="utf-8")
        app = (ROOT / "Dashboard/client/src/App.tsx").read_text(encoding="utf-8")
        self.assertIn("state.account.margin_level > 0", overview)
        self.assertIn("'N/A'", overview)
        self.assertIn("mode === 'INDICATOR_ONLY'", app)
        self.assertIn("mode === 'AI_ONLY'", app)
        self.assertIn("mode === 'HYBRID'", app)

    def test_server_marks_receipt_time_instead_of_trusting_ea_clock(self) -> None:
        manager = (ROOT / "Dashboard/server/state_manager.py").read_text(encoding="utf-8")
        server = (ROOT / "Dashboard/server/dashboard_server.py").read_text(encoding="utf-8")
        self.assertIn('state["received_at"]', manager)
        self.assertIn("datetime.now(timezone.utc).isoformat()", manager)
        self.assertIn('_broadcast({"type": "state", "data": stored})', server)

    def test_mobile_strip_reflows_without_clipping_statistics(self) -> None:
        css = (ROOT / "Dashboard/client/src/index.css").read_text(encoding="utf-8")
        self.assertIn(".strip { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); }", css)
        self.assertGreater(css.rindex(".strip { display: grid;"),
                           css.index("  display: flex; border: 1px solid var(--border);"))

    def test_mobile_statusbar_wraps_instead_of_expanding_the_document(self) -> None:
        css = (ROOT / "Dashboard/client/src/index.css").read_text(encoding="utf-8")
        self.assertIn(".statusbar { height: auto; flex-wrap: wrap;", css)
        self.assertIn(".statusbar .grow, .statusbar .sep { display: none; }", css)

    def test_ai_mobile_visuals_fit_their_panels(self) -> None:
        viz = (ROOT / "Dashboard/client/src/components/shared/NeuralNetViz.tsx").read_text(encoding="utf-8")
        css = (ROOT / "Dashboard/client/src/index.css").read_text(encoding="utf-8")
        self.assertIn("width: '100%', maxWidth: width, height: 'auto'", viz)
        self.assertIn(".netframe {", css)
        self.assertIn("min-width: 0;", css[css.index(".netframe {"):css.index(".netframe {") + 220])
        self.assertIn("max-width: 100%; overflow-x: auto;", css[css.index(".seg {"):css.index(".seg {") + 180])

    def test_mobile_controls_meet_minimum_tap_height(self) -> None:
        css = (ROOT / "Dashboard/client/src/index.css").read_text(encoding="utf-8")
        self.assertIn(".nav-item { flex-shrink: 0; min-height: 44px; }", css)
        self.assertIn(".btn, .icon-btn { height: 44px; }", css)
        self.assertIn(".input, .select { height: 44px; }", css)


class DashboardTransportContractTests(unittest.TestCase):
    def test_dashboard_api_key_reaches_authenticated_state_pushes(self) -> None:
        inputs = (ROOT / "Core/Config/SharedEAInputs.mqh").read_text(encoding="utf-8")
        bridge = (ROOT / "Core/Utils/DashboardBridge.mqh").read_text(encoding="utf-8")
        transport = (ROOT / "Core/Utils/DashBridgeTransport.mqh").read_text(encoding="utf-8")
        orchestrator = (ROOT / "Core/Orchestration/EAOrchestrator.mqh").read_text(encoding="utf-8")
        self.assertIn('InpDashboardApiKey = ""', inputs)
        self.assertIn("config.dashboardApiKey = InpDashboardApiKey", inputs)
        self.assertIn("m_config.dashboardApiKey", orchestrator)
        self.assertIn("m_transport.Initialize(endpoint, enabled, pushIntervalSec,\n                                 requestTimeoutMs, pushTimeoutMs, apiKey)", bridge)
        self.assertIn("m_apiKey = apiKey", transport)
        self.assertIn('if(m_apiKey != "")\n      headers += "Authorization: Bearer " + m_apiKey + "\\r\\n";', transport)
        self.assertIn('StringFind(apiKey, "\\r") >= 0 || StringFind(apiKey, "\\n") >= 0', transport)
        self.assertNotIn('PrintFormat("[DASHBOARD-BRIDGE] Push #%d JSON preview', transport)


if __name__ == "__main__":
    unittest.main()
