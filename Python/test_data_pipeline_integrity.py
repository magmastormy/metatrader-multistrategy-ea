import ast
import json
import unittest
from pathlib import Path
from unittest.mock import patch

import numpy as np
import pandas as pd

from data_pipeline import (
    BASE_FEATURE_COUNT,
    build_dataset_splits,
    build_feature_matrix,
    compute_atr,
    compute_forward_returns,
    _macd_hist_norm,
    _scale_splits,
    prepare_sequences,
    triple_barrier_labels,
    triple_barrier_labels_with_ends,
    verify_native_export,
    finalize_native_export,
)


def write_native_manifest(root, manifest):
    path = root / "manifest.json"
    manifest["dataset_bytes"] = 0
    for _ in range(4):
        path.write_text(json.dumps(manifest), encoding="utf-8")
        total = sum(item.stat().st_size for item in root.iterdir() if item.is_file())
        if manifest["dataset_bytes"] == total:
            return
        manifest["dataset_bytes"] = total
    path.write_text(json.dumps(manifest), encoding="utf-8")


def standalone_macd_hist_norm():
    path = Path(__file__).with_name("mql5_v2.py")
    tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
    names = {"compute_atr", "_ema", "_macd_hist_norm"}
    functions = [
        node for node in tree.body
        if isinstance(node, ast.FunctionDef) and node.name in names
    ]
    namespace = {"np": np}
    exec(compile(ast.Module(body=functions, type_ignores=[]), str(path), "exec"), namespace)
    return namespace["_macd_hist_norm"]


class DataPipelineIntegrityTests(unittest.TestCase):
    def test_scaler_is_per_feature_across_timesteps(self):
        import tempfile
        from pathlib import Path
        import struct

        raw = np.arange(48, dtype=np.float32).reshape(4, 3, 4) / 7.0
        split = (raw, np.array([1, 2, 3, 1]), np.ones(4), raw[:, 0, 0],
                 np.arange(4), np.arange(4))
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "scaler.bin"
            train, _, _, scaler = _scale_splits(split, split, split, str(path))
            self.assertEqual(scaler.n_features_in_, 4)
            expected = (raw - raw.mean(axis=(0, 1))) / raw.std(axis=(0, 1))
            np.testing.assert_allclose(train[0], expected, rtol=1e-5, atol=1e-5)
            data = path.read_bytes()
            count = struct.unpack_from("<i", data)[0]
            self.assertEqual(count, 4)
            self.assertEqual(len(data), 4 + 16 * count)

    def test_lag_features_do_not_wrap_from_final_bar(self):
        bar_count = 80
        index = np.arange(bar_count, dtype=np.float64)
        close = 100.0 + index * 0.03 + np.sin(index / 3.0)
        open_prices = close.copy()
        high = close + 0.2
        low = close - 0.2
        volume = 1000.0 + index

        original = build_feature_matrix(open_prices, high, low, close, volume)

        changed_close = close.copy()
        changed_close[-1] += 8.0
        changed_high = high.copy()
        changed_low = low.copy()
        changed_high[-1] = changed_close[-1] + 0.2
        changed_low[-1] = changed_close[-1] - 0.2
        changed = build_feature_matrix(
            open_prices, changed_high, changed_low, changed_close, volume
        )

        self.assertEqual(original.shape, (bar_count, BASE_FEATURE_COUNT))
        np.testing.assert_allclose(original[:-1], changed[:-1], rtol=0.0, atol=1e-7)

    def test_prepared_sequences_share_one_sample_index(self):
        features = np.arange(30, dtype=np.float32).reshape(10, 3)
        labels = np.array([-1, 0, 1, -1, 0, 1, -1, 0, 1, -1], dtype=np.int8)
        weights = np.array([0.25, 0.75], dtype=np.float32)
        returns = np.array([-0.125, 0.375], dtype=np.float32)
        timestamps = pd.date_range("2026-01-01", periods=10, freq="h").to_numpy()

        X, y, actual_weights, actual_returns, actual_timestamps, actual_end_timestamps = prepare_sequences(
            features,
            labels,
            weights,
            returns,
            timestamps,
            seq_len=3,
            sample_indices=[2, 5],
        )

        np.testing.assert_array_equal(X[0], features[0:3])
        np.testing.assert_array_equal(X[1], features[3:6])
        np.testing.assert_array_equal(y, [labels[2] + 1, labels[5] + 1])
        np.testing.assert_array_equal(actual_weights, weights)
        np.testing.assert_array_equal(actual_returns, returns)
        np.testing.assert_array_equal(actual_timestamps, timestamps[[2, 5]])
        np.testing.assert_array_equal(actual_end_timestamps, actual_timestamps)

    def test_triple_barrier_records_actual_resolution_bar(self):
        close = np.full(8, 100.0)
        high = np.full(8, 100.0)
        low = np.full(8, 100.0)
        atr = np.ones(8)
        high[1] = 102.0
        low[3] = 98.0

        labels, end_bars = triple_barrier_labels_with_ends(
            close, high, low, atr, k=1.0, vertical_bars=2
        )

        self.assertEqual(labels[0], 1)
        self.assertEqual(end_bars[0], 1)
        self.assertEqual(labels[1], -1)
        self.assertEqual(end_bars[1], 3)

        flat = np.full(8, 100.0)
        timeout_labels, timeout_ends = triple_barrier_labels_with_ends(
            flat, flat, flat, atr, k=1.0, vertical_bars=2
        )
        self.assertEqual(timeout_labels[2], 0)
        self.assertEqual(timeout_ends[2], 4)

    def test_macd_normalization_uses_real_bar_atr(self):
        index = np.arange(80, dtype=np.float64)
        close = 100.0 + 0.02 * index + np.sin(index / 3.0)
        high = close + 2.0 + (index % 5) * 0.4
        low = close - 1.0 - (index % 7) * 0.3
        macd = np.zeros(len(close))
        signal = np.zeros(len(close))
        for target, period in ((macd, 12), (signal, 26)):
            alpha = 2.0 / (period + 1)
            target[0] = close[0]
            for position in range(1, len(close)):
                target[position] = alpha * close[position] + (1.0 - alpha) * target[position - 1]
        histogram = macd - signal
        alpha = 2.0 / 10
        signal[0] = histogram[0]
        for position in range(1, len(close)):
            signal[position] = alpha * histogram[position] + (1.0 - alpha) * signal[position - 1]
        expected = (histogram - signal) / (
            compute_atr(high, low, close, 14) + 1e-9
        )

        actual = _macd_hist_norm(close, high, low)

        np.testing.assert_allclose(actual, expected, rtol=1e-7, atol=1e-7)

        standalone_actual = standalone_macd_hist_norm()(close, high, low)
        np.testing.assert_allclose(standalone_actual, expected, rtol=1e-7, atol=1e-7)

    def test_native_onnx_dataset_accepts_seventy_exported_features(self):
        bar_count = 200
        index = np.arange(bar_count, dtype=np.float64)
        close = 100.0 + 0.02 * index + np.sin(index / 3.0)
        frame = pd.DataFrame(
            {
                "date": pd.date_range("2026-01-01", periods=bar_count, freq="h"),
                "open": close,
                "high": close + 0.5,
                "low": close - 0.5,
                "close": close,
                "volume": 1000.0 + index,
                "spread": 2,
                **{
                    f"feature_{feature}": index + feature
                    for feature in range(70)
                },
            }
        )

        with patch("data_pipeline.cusum_filter", return_value=list(range(5, bar_count))):
            train, _, _, _ = build_dataset_splits(
                frame,
                seq_len=4,
                vertical_bars=3,
                expected_feature_count=70,
            )

        self.assertEqual(train[0].shape[2], 70)
        np.testing.assert_array_equal(train[0][0, -1, 69], frame["feature_69"].iloc[5])

    def test_native_onnx_dataset_rejects_raw_ohlcv(self):
        bar_count = 200
        index = np.arange(bar_count, dtype=np.float64)
        close = 100.0 + 0.02 * index + np.sin(index / 3.0)
        frame = pd.DataFrame(
            {
                "date": pd.date_range("2026-01-01", periods=bar_count, freq="h"),
                "open": close,
                "high": close + 0.5,
                "low": close - 0.5,
                "close": close,
                "volume": 1000.0 + index,
                "spread": 2,
            }
        )

        with self.assertRaisesRegex(ValueError, "requires 70 exported features"):
            build_dataset_splits(
                frame,
                seq_len=4,
                vertical_bars=3,
                expected_feature_count=70,
            )

    def test_native_export_accepts_exporter_aliases_and_preserves_spread(self):
        bar_count = 200
        index = np.arange(bar_count, dtype=np.float64)
        close = 100.0 + 0.02 * index + np.sin(index / 3.0)
        frame = pd.DataFrame(
            {
                "symbol": "EURUSD",
                "timeframe": "PERIOD_H1",
                "timestamp": pd.date_range("2026-01-01", periods=bar_count, freq="h"),
                "open": close,
                "high": close + 0.5,
                "low": close - 0.5,
                "close": close,
                "tick_volume": 1000.0 + index,
                "spread": 2,
                **{f"feature_{feature}": index + feature for feature in range(70)},
            }
        )

        with patch("data_pipeline.cusum_filter", return_value=list(range(5, bar_count))):
            train, _, _, _ = build_dataset_splits(
                frame, seq_len=4, vertical_bars=3, expected_feature_count=70
            )

        self.assertEqual(train[0].shape[2], 70)
        np.testing.assert_array_equal(train[0][0, -1, 69], frame["feature_69"].iloc[5])

    def test_native_export_rejects_missing_tick_features_instead_of_imputing_zero(self):
        bar_count = 200
        index = np.arange(bar_count, dtype=np.float64)
        close = 100.0 + 0.02 * index + np.sin(index / 3.0)
        frame = pd.DataFrame(
            {
                "date": pd.date_range("2026-01-01", periods=bar_count, freq="h"),
                "open": close,
                "high": close + 0.5,
                "low": close - 0.5,
                "close": close,
                "volume": 1000.0 + index,
                "spread": 2,
                **{f"feature_{feature}": index + feature for feature in range(70)},
            }
        )
        frame.loc[5, "feature_55"] = np.nan

        with patch("data_pipeline.cusum_filter", return_value=list(range(5, bar_count))):
            with self.assertRaisesRegex(ValueError, "missing or non-finite native features"):
                build_dataset_splits(
                    frame, seq_len=4, vertical_bars=3, expected_feature_count=70
                )

    def test_forward_returns_deduct_historical_spread_when_supplied(self):
        close = np.array([100.0, 101.0, 102.0, 103.0])
        spread = np.array([2.0, 4.0, 6.0, 8.0])
        gross = compute_forward_returns(close, [0, 1], holding_bars=2)
        net = compute_forward_returns(close, [0, 1], holding_bars=2, spread=spread)
        np.testing.assert_allclose(net, gross - spread[:2] / close[:2], atol=1e-7)

    def test_native_export_loads_one_symbol_at_a_time_with_a_memory_preflight(self):
        import json
        import tempfile
        from data_pipeline import iter_native_symbol_frames

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            rows = []
            for hour in range(4):
                rows.append([
                    "EURUSD", "PERIOD_H1", f"2026.01.01 {hour:02d}:00:00",
                    "1.1", "1.2", "1.0", "1.15", "100", "2",
                    *["0.25"] * 70, "-1", "0",
                ])
            header = [
                "symbol", "timeframe", "date", "open", "high", "low", "close",
                "volume", "spread", *[f"feature_{index:02d}" for index in range(70)],
                "family_id", "asset_class",
            ]
            payload = (",".join(header) + "\r\n" + "\r\n".join(",".join(row) for row in rows) + "\r\n").encode("ascii")
            checksum = 14695981039346656037
            for byte in payload:
                checksum = ((checksum ^ byte) * 1099511628211) & 0xFFFFFFFFFFFFFFFF
            (root / "EURUSD_PERIOD_H1_20260101_20260101.csv").write_bytes(payload)
            metadata = {
                "schema_version": 1, "file": "EURUSD_PERIOD_H1_20260101_20260101.csv", "symbol": "EURUSD",
                "timeframe": "PERIOD_H1", "start": rows[0][2], "end": rows[-1][2],
                "chunk_start": "2026.01.01 00:00:00", "chunk_end": "2026.01.01 23:59:59",
                "rows": 4, "bytes": len(payload), "checksum_algorithm": "fnv1a64",
                "checksum": f"{checksum:016X}", "feature_profile": "mt5-native70",
                "tick_features": "bar-bounded", "signature": "test",
            }
            (root / "EURUSD_PERIOD_H1_20260101_20260101.csv.done.json").write_text(json.dumps(metadata), encoding="utf-8")
            manifest = {
                "schema_version": 1, "status": "complete", "feature_profile": "mt5-native70",
                "sequence_length": 60, "feature_count": 70, "symbols_requested": ["EURUSD"],
                "symbols_missing": [], "symbols_without_rows": [], "symbols_incomplete": [],
                "budget_limited": False, "max_dataset_bytes": 40000000000,
                "dataset_bytes": 0, "chunks_this_run": [],
                "from_date": "2026.01.01 00:00:00", "to_date": "2026.01.01 23:59:59",
                "chunk_days": 1,
            }
            write_native_manifest(root, manifest)

            frames = list(iter_native_symbol_frames(root, expected_symbols=["EURUSD"]))
            self.assertEqual(len(frames), 1)
            self.assertEqual(frames[0]["symbol"].tolist(), ["EURUSD"] * 4)
            self.assertEqual(frames[0]["spread"].tolist(), [2] * 4)
            with self.assertRaisesRegex(ValueError, "ingestion memory preflight"):
                list(iter_native_symbol_frames(root, expected_symbols=["EURUSD"], max_ingest_bytes=1))

    def test_native_export_verifier_checks_budget_schema_rows_and_checksum(self):
        import csv
        import json
        import tempfile

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            header = [
                "symbol", "timeframe", "date", "open", "high", "low", "close",
                "volume", "spread", *[f"feature_{index:02d}" for index in range(70)],
                "family_id", "asset_class",
            ]
            row = [
                "EURUSD", "PERIOD_H1", "2026.01.01 01:00:00", "1.1", "1.2",
                "1.0", "1.15", "100", "2", *["0.25"] * 70, "-1", "0",
            ]
            payload = (",".join(header) + "\r\n" + ",".join(row) + "\r\n").encode("ascii")
            checksum = 14695981039346656037
            for byte in payload:
                checksum = ((checksum ^ byte) * 1099511628211) & 0xFFFFFFFFFFFFFFFF
            (root / "EURUSD_PERIOD_H1_20260101_20260101.csv").write_bytes(payload)
            metadata = {
                "schema_version": 1, "file": "EURUSD_PERIOD_H1_20260101_20260101.csv", "symbol": "EURUSD",
                "timeframe": "PERIOD_H1", "start": row[2], "end": row[2],
                "chunk_start": "2026.01.01 00:00:00", "chunk_end": "2026.01.01 23:59:59",
                "rows": 1, "bytes": len(payload), "checksum_algorithm": "fnv1a64",
                "checksum": f"{checksum:016X}", "feature_profile": "mt5-native70",
                "tick_features": "bar-bounded", "signature": "test",
            }
            (root / "EURUSD_PERIOD_H1_20260101_20260101.csv.done.json").write_text(json.dumps(metadata), encoding="utf-8")
            manifest = {
                "schema_version": 1, "status": "complete", "feature_profile": "mt5-native70",
                "sequence_length": 60, "feature_count": 70, "symbols_requested": ["EURUSD"],
                "symbols_missing": [], "symbols_without_rows": [], "symbols_incomplete": [],
                "budget_limited": False, "max_dataset_bytes": 40000000000,
                "dataset_bytes": 0, "chunks_this_run": [],
                "from_date": "2026.01.01 00:00:00", "to_date": "2026.01.01 23:59:59",
                "chunk_days": 1,
            }
            write_native_manifest(root, manifest)

            report = verify_native_export(root, expected_symbols=["EURUSD"])
            self.assertEqual(report["rows"], 1)
            self.assertEqual(report["symbols_with_rows"], ["EURUSD"])

            manifest["symbols_incomplete"] = ["EURUSD"]
            write_native_manifest(root, manifest)
            with self.assertRaisesRegex(ValueError, "cannot be marked complete"):
                verify_native_export(root, expected_symbols=["EURUSD"])

            manifest["status"] = "partial"
            write_native_manifest(root, manifest)
            report = verify_native_export(root, expected_symbols=["EURUSD"])
            self.assertEqual(report["symbols_incomplete"], ["EURUSD"])

            with self.assertRaisesRegex(ValueError, "checksum"):
                (root / "EURUSD_PERIOD_H1_20260101_20260101.csv").write_bytes(payload.replace(b"0.25", b"0.35", 1))
                verify_native_export(root, expected_symbols=["EURUSD"])

    def test_native_export_verifier_enforces_schedule_and_ohlc_semantics(self):
        import csv
        import json
        import tempfile

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            header = [
                "symbol", "timeframe", "date", "open", "high", "low", "close",
                "volume", "spread", *[f"feature_{index:02d}" for index in range(70)],
                "family_id", "asset_class",
            ]

            def write_chunk(filename, row):
                payload = (",".join(header) + "\r\n" + ",".join(row) + "\r\n").encode("ascii")
                checksum = 14695981039346656037
                for byte in payload:
                    checksum = ((checksum ^ byte) * 1099511628211) & 0xFFFFFFFFFFFFFFFF
                (root / filename).write_bytes(payload)
                metadata = {
                    "schema_version": 1, "file": filename, "symbol": "EURUSD",
                    "timeframe": "PERIOD_H1", "start": row[2], "end": row[2],
                    "chunk_start": "2026.01.01 00:00:00", "chunk_end": "2026.01.01 23:59:59",
                    "rows": 1, "bytes": len(payload), "checksum_algorithm": "fnv1a64",
                    "checksum": f"{checksum:016X}", "feature_profile": "mt5-native70",
                    "tick_features": "bar-bounded", "signature": "test|20260101|20260101",
                }
                (root / (filename + ".done.json")).write_text(json.dumps(metadata), encoding="utf-8")
                return len(payload)

            payload_bytes = write_chunk("EURUSD_PERIOD_H1_20260101_20260101.csv", [
                "EURUSD", "PERIOD_H1", "2026.01.01 01:00:00", "1.1", "1.2",
                "1.0", "1.15", "100", "2", *["0.25"] * 70, "-1", "0",
            ])
            manifest = {
                "schema_version": 1, "status": "complete", "feature_profile": "mt5-native70",
                "sequence_length": 60, "feature_count": 70, "symbols_requested": ["EURUSD"],
                "symbols_missing": [], "symbols_without_rows": [], "symbols_incomplete": [],
                "budget_limited": False, "max_dataset_bytes": 40000000000,
                "dataset_bytes": payload_bytes, "chunks_this_run": [],
                "from_date": "2026.01.01 00:00:00", "to_date": "2026.01.02 23:59:59",
                "chunk_days": 1,
            }
            write_native_manifest(root, manifest)
            with self.assertRaisesRegex(ValueError, "missing scheduled chunks"):
                verify_native_export(root, expected_symbols=["EURUSD"])

            manifest["status"] = "partial"
            manifest["symbols_incomplete"] = ["EURUSD"]
            write_native_manifest(root, manifest)
            self.assertEqual(verify_native_export(root, expected_symbols=["EURUSD"])["rows"], 1)

            write_chunk("EURUSD_PERIOD_H1_20260101_20260101.csv", [
                "EURUSD", "PERIOD_H1", "2026.01.01 01:00:00", "1.1", "1.05",
                "1.0", "1.15", "100", "2", *["0.25"] * 70, "-1", "0",
            ])
            write_native_manifest(root, manifest)
            with self.assertRaisesRegex(ValueError, "Invalid OHLC"):
                verify_native_export(root, expected_symbols=["EURUSD"])

    def test_native_export_verifier_rejects_budget_overflow_and_injected_symbols(self):
        import json
        import tempfile

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            manifest = {
                "schema_version": 1, "status": "complete", "feature_profile": "mt5-native70",
                "sequence_length": 60, "feature_count": 70, "symbols_requested": ["EURUSD"],
                "symbols_missing": [], "symbols_without_rows": [], "symbols_incomplete": [],
                "budget_limited": False, "max_dataset_bytes": 40000000000,
                "dataset_bytes": 0, "chunks_this_run": [],
            }
            write_native_manifest(root, manifest)
            with self.assertRaisesRegex(ValueError, "hard dataset byte cap"):
                verify_native_export(root, expected_symbols=["EURUSD"], max_dataset_bytes=10)

            manifest["symbols_requested"].append("VOLATILITY_75_INDEX")
            write_native_manifest(root, manifest)
            with self.assertRaisesRegex(ValueError, "configured symbol universe"):
                verify_native_export(root, expected_symbols=["EURUSD"])

            manifest["symbols_requested"] = ["EURUSD"]
            manifest["max_dataset_bytes"] = 50_000_000_000
            manifest["status"] = "partial"
            manifest["symbols_without_rows"] = ["EURUSD"]
            manifest["from_date"] = "2026.01.01 00:00:00"
            manifest["to_date"] = "2026.01.01 23:59:59"
            manifest["chunk_days"] = 1
            write_native_manifest(root, manifest)
            with self.assertRaisesRegex(ValueError, "hard dataset byte cap"):
                verify_native_export(
                    root,
                    expected_symbols=["EURUSD"],
                    max_dataset_bytes=50_000_000_000,
                )

    def test_interrupted_native_export_finalization_requires_an_explicit_end_date(self):
        import tempfile

        with tempfile.TemporaryDirectory() as directory:
            with self.assertRaisesRegex(ValueError, "must declare to_date"):
                finalize_native_export(directory)

    def test_verification_cli_does_not_require_a_finalization_end_date(self):
        import subprocess
        import sys
        import tempfile

        with tempfile.TemporaryDirectory() as directory:
            result = subprocess.run(
                [sys.executable, str(Path(__file__).with_name("data_pipeline.py")), directory],
                capture_output=True,
                text=True,
                check=False,
            )
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("--to-date", result.stderr)
        self.assertIn("manifest.json", result.stderr)

    def test_interrupted_native_export_can_publish_a_verified_partial_manifest(self):
        import json
        import tempfile

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            row = [
                "EURUSD", "PERIOD_H1", "2026.01.01 01:00:00", "1.1", "1.2",
                "1.0", "1.15", "100", "2", *["0.25"] * 70, "-1", "0",
            ]
            header = [
                "symbol", "timeframe", "date", "open", "high", "low", "close",
                "volume", "spread", *[f"feature_{index:02d}" for index in range(70)],
                "family_id", "asset_class",
            ]
            payload = (",".join(header) + "\r\n" + ",".join(row) + "\r\n").encode("ascii")
            checksum = 14695981039346656037
            for byte in payload:
                checksum = ((checksum ^ byte) * 1099511628211) & 0xFFFFFFFFFFFFFFFF
            filename = "EURUSD_PERIOD_H1_20260101_20260101.csv"
            (root / filename).write_bytes(payload)
            metadata = {
                "schema_version": 1, "file": filename, "symbol": "EURUSD",
                "timeframe": "PERIOD_H1", "start": row[2], "end": row[2],
                "chunk_start": "2026.01.01 00:00:00", "chunk_end": "2026.01.01 23:59:59",
                "rows": 1, "bytes": len(payload), "checksum_algorithm": "fnv1a64",
                "checksum": f"{checksum:016X}", "feature_profile": "mt5-native70",
                "tick_features": "bar-bounded", "signature": "test",
            }
            (root / (filename + ".done.json")).write_text(json.dumps(metadata), encoding="utf-8")
            (root / "manifest.json").write_text('{"status":"partial","dataset_bytes":0}\n', encoding="utf-8")

            report = finalize_native_export(
                root,
                expected_symbols=["EURUSD", "GBPJPY"],
                from_date="2026.01.01 00:00:00",
                to_date="2026.01.01 23:59:59",
                chunk_days=1,
            )
            self.assertEqual(report["status"], "partial")
            self.assertEqual(report["symbols_incomplete"], ["EURUSD"])
            self.assertEqual(report["symbols_without_rows"], ["GBPJPY"])
            self.assertEqual(report["aggregate_bytes"], sum(p.stat().st_size for p in root.iterdir()))
            self.assertEqual(report, verify_native_export(root, expected_symbols=["EURUSD", "GBPJPY"]))

    def test_interrupted_manifest_finalization_rejects_active_writes_and_rolls_back_invalid_data(self):
        import json
        import tempfile

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            stale = b'{"status":"partial","dataset_bytes":0}\r\n'
            manifest_path = root / "manifest.json"
            manifest_path.write_bytes(stale)
            pending = root / "EURUSD_PERIOD_H1_20260101_20260101.csv.tmp"
            pending.write_bytes(b"incomplete")
            with self.assertRaisesRegex(ValueError, "active temporary"):
                finalize_native_export(
                    root, expected_symbols=["EURUSD"],
                    from_date="2026.01.01 00:00:00", to_date="2026.01.01 23:59:59",
                )
            self.assertEqual(manifest_path.read_bytes(), stale)
            pending.unlink()
            (root / "EURUSD_PERIOD_H1_20260101_20260101.csv").write_bytes(b"bad,csv\n")
            with self.assertRaisesRegex(ValueError, "Missing completion metadata"):
                finalize_native_export(
                    root, expected_symbols=["EURUSD"],
                    from_date="2026.01.01 00:00:00", to_date="2026.01.01 23:59:59",
                )
            self.assertEqual(manifest_path.read_bytes(), stale)

    def test_dataset_splits_use_global_chronological_boundaries_across_symbols(self):
        frames = []
        bar_indices = np.arange(200, dtype=np.float64)
        for symbol, start in (("AAA", "2026-01-01"), ("BBB", "2026-01-02")):
            close = 100.0 + 0.02 * bar_indices + np.sin(bar_indices / 3.0)
            frames.append(pd.DataFrame({
                "symbol": symbol,
                "date": pd.date_range(start, periods=200, freq="h"),
                "open": close,
                "high": close + 0.5,
                "low": close - 0.5,
                "close": close,
                "volume": 1000.0 + bar_indices,
                **{f"feature_{i}": bar_indices for i in range(BASE_FEATURE_COUNT)},
            }))
        frame = pd.concat(frames, ignore_index=True)

        with patch("data_pipeline.cusum_filter", return_value=list(range(5, 200))):
            train, val, test, _ = build_dataset_splits(
                frame, seq_len=4, vertical_bars=3,
                train_ratio=0.60, val_ratio=0.20,
            )

        self.assertLess(max(pd.to_datetime(train[5])), min(pd.to_datetime(val[4])))
        self.assertLess(max(pd.to_datetime(val[5])), min(pd.to_datetime(test[4])))

    def test_dataset_splits_do_not_label_or_build_sequences_across_history_gaps(self):
        bar_count = 200
        bar_indices = np.arange(bar_count, dtype=np.float64)
        close = 100.0 + 0.25 * bar_indices
        timestamps = pd.date_range("2026-01-02", periods=bar_count, freq="h").to_numpy().copy()
        timestamps[100:] += pd.Timedelta(hours=72)
        frame = pd.DataFrame({
            "symbol": "EURUSD",
            "timeframe": "PERIOD_H1",
            "date": timestamps,
            "open": close,
            "high": close + 0.5,
            "low": close - 0.5,
            "close": close,
            "volume": 1000.0 + bar_indices,
            **{f"feature_{i}": bar_indices for i in range(BASE_FEATURE_COUNT)},
        })

        with patch("data_pipeline.cusum_filter", return_value=list(range(5, bar_count))):
            train, val, test, _ = build_dataset_splits(
                frame, seq_len=4, vertical_bars=3,
                train_ratio=0.60, val_ratio=0.20,
            )

        sample_timestamps = np.concatenate([split[4] for split in (train, val, test)])
        self.assertNotIn(pd.Timestamp(timestamps[99]), pd.to_datetime(sample_timestamps))
        for split in (train, val, test):
            for sequence, timestamp in zip(split[0], split[4]):
                expected = np.arange(
                    bar_indices[pd.DatetimeIndex(timestamps).get_loc(timestamp)] - 3,
                    bar_indices[pd.DatetimeIndex(timestamps).get_loc(timestamp)] + 1,
                )
                np.testing.assert_array_equal(sequence[:, 0], expected)

    def test_dataset_splits_exclude_incomplete_vertical_horizons(self):
        bar_count = 200
        vertical_bars = 3
        seq_len = 4
        bar_indices = np.arange(bar_count, dtype=np.float64)
        close = 100.0 + 0.25 * bar_indices + 0.01 * np.sin(bar_indices)
        timestamps = pd.date_range("2026-01-01", periods=bar_count, freq="h")
        frame = pd.DataFrame(
            {
                "date": timestamps,
                "open": close,
                "high": close + 0.5,
                "low": close - 0.5,
                "close": close,
                "volume": 1000.0 + bar_indices,
                **{f"feature_{i}": bar_indices for i in range(BASE_FEATURE_COUNT)},
            }
        )
        events = list(range(5, bar_count))

        with patch("data_pipeline.cusum_filter", return_value=events):
            train, val, test, _ = build_dataset_splits(
                frame,
                seq_len=seq_len,
                vertical_bars=vertical_bars,
                train_ratio=0.70,
                val_ratio=0.15,
            )

        expected_labels, expected_end_bars = triple_barrier_labels_with_ends(
            close,
            close + 0.5,
            close - 0.5,
            compute_atr(close + 0.5, close - 0.5, close, 14),
            vertical_bars=vertical_bars,
        )
        all_sample_bars = []
        for split in (train, val, test):
            X, y, _, returns, split_timestamps, split_label_end_timestamps = split
            for position, timestamp in enumerate(split_timestamps):
                sample_index = int(
                    (pd.Timestamp(timestamp) - timestamps[0]).total_seconds() // 3600
                )
                all_sample_bars.append(sample_index)
                np.testing.assert_array_equal(
                    X[position, :, 0],
                    bar_indices[sample_index - seq_len + 1 : sample_index + 1],
                )
                self.assertEqual(y[position], int(expected_labels[sample_index]) + 1)
                expected_return = (
                    close[sample_index + vertical_bars] - close[sample_index]
                ) / close[sample_index]
                self.assertAlmostEqual(float(returns[position]), expected_return, places=6)
                self.assertEqual(
                    pd.Timestamp(split_label_end_timestamps[position]),
                    timestamps[expected_end_bars[sample_index]],
                )

        self.assertEqual(max(all_sample_bars), bar_count - vertical_bars - 1)
        self.assertNotIn(bar_count - vertical_bars, all_sample_bars)
        self.assertNotIn(bar_count - 1, all_sample_bars)
        self.assertLess(max(pd.to_datetime(train[5])), min(pd.to_datetime(val[4])))
        self.assertLess(max(pd.to_datetime(val[5])), min(pd.to_datetime(test[4])))


if __name__ == "__main__":
    unittest.main()
