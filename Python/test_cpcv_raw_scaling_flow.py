"""Regression checks for canonical raw-feature CPCV and thin notebook wrappers."""

import ast
import importlib.util
import io
import json
import sys
import tempfile
import types
import unittest
from contextlib import redirect_stdout
from itertools import combinations
from pathlib import Path
from unittest.mock import Mock, patch

import numpy as np
import torch
from sklearn.preprocessing import RobustScaler
from torch.utils.data import DataLoader, Dataset

from data_pipeline import _scale_splits
from validate_model import (
    fit_fold_feature_scaler,
    purged_time_split_indices,
    transform_fold_features,
)


PYTHON_DIR = Path(__file__).resolve().parent
NOTEBOOK_NAMES = (
    "train_all_models_colab.ipynb",
    "EA_Model_Training_Kaggle.ipynb",
    "Multi_Mt5_Colab_Notebook.ipynb",
)
DUPLICATED_IMPLEMENTATION_NAMES = {
    "build_dataset_splits", "_scale_splits", "fit_fold_feature_scaler",
    "transform_fold_features", "purged_time_split_indices", "run_cpcv",
    "triple_barrier_labels", "triple_barrier_labels_with_ends",
    "prepare_sequences", "train_candidate", "export_onnx", "instantiate_models",
}


def source_tree(filename):
    path = PYTHON_DIR / filename
    return ast.parse(path.read_text(encoding="utf-8"), filename=str(path))


def notebook_code(name):
    notebook = json.loads((PYTHON_DIR / name).read_text(encoding="utf-8"))
    return [
        "".join(cell.get("source", []))
        for cell in notebook["cells"]
        if cell.get("cell_type") == "code"
    ]


def find_code(name, marker):
    matches = [source for source in notebook_code(name) if marker in source]
    if len(matches) != 1:
        raise AssertionError(f"Expected one code cell containing {marker!r}, found {len(matches)}")
    return matches[0]


def call_keywords(call):
    return {keyword.arg: keyword.value for keyword in call.keywords}


class CpcvRawScalingFlowTests(unittest.TestCase):
    def test_all_wrappers_invoke_native_60x70_manifest_trainer_without_ml_copies(self):
        expected = [
            sys.executable, str(Path("/project") / "train_model.py"),
            "--manifest", str(Path("/native/AITraining_Native70")),
            "--deployment-target", "mt5-onnx", "--seq-len", "60",
            "--model", "ensemble", "--epochs", "60", "--batch-size", "64",
            "--device", "cuda", "--output", str(Path("/models/mt5_native70.onnx")),
            "--scaler-output", str(Path("/models/scaler.bin")),
        ]
        for name in NOTEBOOK_NAMES:
            with self.subTest(notebook=name):
                source = find_code(name, "training_command = [")
                check_call = Mock()
                namespace = {
                    "sys": sys, "Path": Path,
                    "subprocess": types.SimpleNamespace(check_call=check_call),
                    "PROJECT_DIR": Path("/project"),
                    "NATIVE_EXPORT_DIR": Path("/native/AITraining_Native70"),
                    "MODEL_OUTPUT": Path("/models/mt5_native70.onnx"),
                    "SCALER_OUTPUT": Path("/models/scaler.bin"),
                    "DEVICE": "cuda",
                    "ACCELERATOR_ARGS": [],
                }
                exec(compile(source, f"<{name}:trainer invocation>", "exec"), namespace)
                self.assertEqual(namespace["training_command"], expected)
                check_call.assert_called_once_with(expected, cwd=str(Path("/project")))
                self.assertNotIn("--force-export", namespace["training_command"])
                preflight = find_code(name, "from data_pipeline import verify_native_export")
                self.assertIn(
                    'manifest.get("sequence_length") != 60 or manifest.get("feature_count") != 70',
                    preflight,
                )
                self.assertIn('range(70)', preflight)

                definitions = set()
                for cell in notebook_code(name):
                    tree = ast.parse(cell)
                    definitions.update(
                        node.name for node in ast.walk(tree)
                        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef))
                    )
                self.assertFalse(definitions & DUPLICATED_IMPLEMENTATION_NAMES)

    def test_trainer_scales_candidates_but_cpcv_receives_raw_training_split(self):
        tree = source_tree("train_model.py")
        main = next(node for node in tree.body if isinstance(node, ast.FunctionDef) and node.name == "main")
        assignments = {
            target.id: node.value
            for node in main.body if isinstance(node, ast.Assign)
            for target in node.targets if isinstance(target, ast.Name)
        }
        self.assertIsInstance(assignments["arrays"], ast.Name)
        self.assertEqual(assignments["arrays"].id, "raw_train_split")
        scale_call = next(
            node for node in ast.walk(main)
            if isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and node.func.id == "_scale_splits"
        )
        self.assertEqual([arg.id for arg in scale_call.args], ["raw_train_split", "raw_val_split", "raw_test_split"])
        cpcv_call = next(
            node for node in ast.walk(main)
            if isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and node.func.id == "run_cpcv"
        )
        for keyword, expected in {
            "X": "X_all", "bar_returns": "returns_all",
            "timestamps": "timestamps_all", "label_end_timestamps": "label_end_timestamps_all",
        }.items():
            value = call_keywords(cpcv_call)[keyword]
            self.assertIsInstance(value, ast.Name)
            self.assertEqual(value.id, expected)
        self.assertNotIn("raw_test_split", ast.unparse(cpcv_call))
        self.assertNotIn("raw_val_split", ast.unparse(cpcv_call))

    def test_trainer_fold_callback_fits_raw_fit_rows_and_scales_fold_validation(self):
        main = next(
            node for node in source_tree("train_model.py").body
            if isinstance(node, ast.FunctionDef) and node.name == "main"
        )
        callback = next(
            node for node in ast.walk(main)
            if isinstance(node, ast.FunctionDef) and node.name == "fold_model_path"
        )
        raw = np.arange(8 * 60 * 70, dtype=np.float32).reshape(8, 60, 70)
        timestamps = np.arange(8).astype("datetime64[h]")
        arrays = (
            raw, np.arange(8) % 3, np.ones(8), np.full(8, 0.01, dtype=np.float32),
            timestamps, timestamps,
        )
        train_candidate = Mock(return_value=(0.1, object()))
        export_onnx = Mock()
        instantiate_models = Mock(return_value={"mlp": object()})
        namespace = {
            "np": np, "arrays": arrays, "train_candidate": train_candidate,
            "export_onnx": export_onnx, "instantiate_models": instantiate_models,
            "purged_time_split_indices": purged_time_split_indices,
            "fit_fold_feature_scaler": fit_fold_feature_scaler,
            "transform_fold_features": transform_fold_features,
            "best_name": "mlp", "metadata": types.SimpleNamespace(seq_len=60, n_features=70),
            "args": types.SimpleNamespace(epochs=1, batch_size=2, lr=0.001, weight_decay=0.0, device="cpu", patience=20),
            "ddp_devices": None,
            "fold_dir": Path(tempfile.gettempdir()),
        }
        exec(compile(ast.Module(body=[callback], type_ignores=[]), "train_model.py", "exec"), namespace)
        train_idx = np.arange(8)
        path, scaler = namespace["fold_model_path"](0, train_idx)
        fit_idx, val_idx = purged_time_split_indices(train_idx, arrays[4], arrays[5], validation_ratio=0.15)
        expected_scaler = fit_fold_feature_scaler(raw, fit_idx)
        np.testing.assert_allclose(scaler.mean_, expected_scaler.mean_)
        np.testing.assert_allclose(scaler.scale_, expected_scaler.scale_)
        fit_split = train_candidate.call_args.kwargs["train_split"]
        val_split = train_candidate.call_args.kwargs["val_split"]
        np.testing.assert_allclose(fit_split[0], transform_fold_features(raw[fit_idx], scaler))
        np.testing.assert_allclose(val_split[0], transform_fold_features(raw[val_idx], scaler))
        self.assertFalse(np.shares_memory(fit_split[0], raw))
        self.assertTrue(path.endswith("fold_0.onnx"))
        export_onnx.assert_called_once()

    def test_standalone_cpcv_executes_with_raw_outer_training_features(self):
        tree = source_tree("mql5_v2.py")
        run_cpcv_call = next(
            node.value for node in tree.body
            if isinstance(node, ast.Assign)
            and isinstance(node.value, ast.Call)
            and isinstance(node.value.func, ast.Name) and node.value.func.id == "run_cpcv"
        )
        keywords = call_keywords(run_cpcv_call)
        for name in ("X", "y", "bar_returns", "timestamps", "label_end_timestamps"):
            value = keywords[name]
            self.assertIsInstance(value, ast.Subscript)
            self.assertEqual(value.value.id, "raw_train_split")
        self.assertNotIn("raw_val_split", ast.unparse(run_cpcv_call))
        self.assertNotIn("raw_test_split", ast.unparse(run_cpcv_call))

        names = {
            "TradingDataset", "purge_embargo", "cpcv_folds", "psr", "apply_costs", "run_cpcv",
        }
        definitions = [
            node for node in tree.body
            if isinstance(node, (ast.FunctionDef, ast.ClassDef)) and node.name in names
        ]
        fit_inputs = []
        transformed_inputs = []
        transformed_outputs = []

        class RecordingScaler(RobustScaler):
            def fit(self, X, y=None):
                fit_inputs.append(X.copy())
                return super().fit(X, y)

            def transform(self, X):
                transformed_inputs.append(X.copy())
                result = super().transform(X)
                transformed_outputs.append(result.copy())
                return result

        class FakeModel(torch.nn.Module):
            def __init__(self):
                super().__init__()
                self.bias = torch.nn.Parameter(torch.zeros(3))

            def forward(self, features):
                logits = self.bias.expand(len(features), -1).clone()
                logits[:, 2] = 1.0
                return logits

        namespace = {
            "np": np, "torch": torch, "nn": torch.nn, "DataLoader": DataLoader,
            "Dataset": Dataset, "RobustScaler": RecordingScaler, "combinations": combinations,
        }
        exec(compile(ast.Module(body=definitions, type_ignores=[]), "mql5_v2.py", "exec"), namespace)
        features = np.arange(9 * 2 * 2, dtype=np.float32).reshape(9, 2, 2) * 100.0
        timestamps = np.arange(9).astype("datetime64[s]")
        with redirect_stdout(io.StringIO()):
            result = namespace["run_cpcv"](
                model_factory=FakeModel, X=features, y=np.arange(9) % 3,
                bar_returns=np.full(9, 0.01, dtype=np.float32), timestamps=timestamps,
                label_end_timestamps=timestamps, n_splits=3, annualization=1.0,
                cost_bps=0.0, epochs=1, batch_size=4, device="cpu",
            )
        folds = namespace["cpcv_folds"](
            timestamps.astype(np.int64), timestamps.astype(np.int64), n_splits=3
        )
        self.assertEqual(len(fit_inputs), len(folds))
        self.assertEqual(len(transformed_inputs), 2 * len(folds))
        for position, (train_idx, test_idx) in enumerate(folds):
            np.testing.assert_array_equal(fit_inputs[position], features[train_idx].reshape(-1, 2))
            np.testing.assert_array_equal(
                transformed_inputs[2 * position + 1], features[test_idx].reshape(-1, 2)
            )
            scaler = RobustScaler(quantile_range=(5.0, 95.0)).fit(fit_inputs[position])
            np.testing.assert_allclose(
                transformed_outputs[2 * position + 1],
                scaler.transform(features[test_idx].reshape(-1, 2)),
            )
        self.assertTrue(result["deploy_gate"])

    def test_validator_keeps_features_raw_and_pairs_each_fold_with_its_scaler(self):
        tree = source_tree("validate_model.py")
        main = next(node for node in tree.body if isinstance(node, ast.FunctionDef) and node.name == "main")
        self.assertFalse(any(
            isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and node.func.id == "_scale_splits"
            for node in ast.walk(main)
        ))
        concatenations = {
            target.id: node.value for node in main.body if isinstance(node, ast.Assign)
            for target in node.targets if isinstance(target, ast.Name)
        }
        for name, index in (("X", 0), ("returns", 3), ("timestamps", 4), ("label_end_timestamps", 5)):
            call = concatenations[name]
            self.assertEqual([ast.unparse(arg) for arg in call.args[0].elts], [
                f"train[{index}]", f"val[{index}]", f"test[{index}]",
            ])
        callback = next(
            node for node in ast.walk(main)
            if isinstance(node, ast.FunctionDef) and node.name == "fold_model_artifact"
        )
        scaler = object()
        joblib = types.ModuleType("joblib")
        joblib.load = Mock(return_value=scaler)
        namespace = {
            "np": np,
            "args": types.SimpleNamespace(
                fold_model_template="fold_{fold}.onnx", fold_scaler_template="scaler_{fold}.pkl"
            ),
        }
        exec(compile(ast.Module(body=[callback], type_ignores=[]), "validate_model.py", "exec"), namespace)
        with patch.dict(sys.modules, {"joblib": joblib}):
            self.assertEqual(namespace["fold_model_artifact"](2, np.arange(3)), ("fold_2.onnx", scaler))
        joblib.load.assert_called_once_with("scaler_2.pkl")

    def test_deployment_scaler_and_cpcv_scaler_fit_only_their_authorized_rows(self):
        raw = np.arange(4 * 3 * 70, dtype=np.float32).reshape(4, 3, 70)
        splits = tuple((
            raw[indices], np.arange(len(raw[indices])) % 3, np.ones(len(raw[indices])),
            np.zeros(len(raw[indices])), np.arange(len(raw[indices])), np.arange(len(raw[indices])),
        ) for indices in (slice(0, 2), slice(2, 3), slice(3, 4)))
        train, val, test, scaler = _scale_splits(*splits)
        np.testing.assert_allclose(scaler.mean_, raw[:2].mean(axis=(0, 1)))
        np.testing.assert_allclose(scaler.scale_, raw[:2].std(axis=(0, 1)))
        np.testing.assert_allclose(val[0], (raw[2:3] - scaler.mean_) / scaler.scale_, rtol=1e-5)
        np.testing.assert_allclose(test[0], (raw[3:4] - scaler.mean_) / scaler.scale_, rtol=1e-5)

        fold_scaler = fit_fold_feature_scaler(raw, np.array([0]))
        np.testing.assert_allclose(fold_scaler.mean_, raw[:1].mean(axis=(0, 1)))
        np.testing.assert_allclose(fold_scaler.scale_, raw[:1].std(axis=(0, 1)))
        np.testing.assert_allclose(
            transform_fold_features(raw[[3]], fold_scaler),
            (raw[[3]] - fold_scaler.mean_) / fold_scaler.scale_, rtol=1e-5,
        )

    def test_generated_colab_handoff_matches_existing_ea_resource_contract(self):
        spec = importlib.util.spec_from_file_location("write_colab", PYTHON_DIR / "write_colab.py")
        module = importlib.util.module_from_spec(spec)
        assert spec.loader is not None
        spec.loader.exec_module(module)
        generated = json.loads((PYTHON_DIR / "train_all_models_colab.ipynb").read_text(encoding="utf-8"))
        self.assertEqual(module.notebook, generated)
        handoff = find_code("train_all_models_colab.ipynb", "DEPLOYMENT HANDOFF")
        self.assertIn("MANUAL REVIEW REQUIRED", handoff)
        self.assertIn("Resources/model.onnx", handoff)
        self.assertIn("Resources/scaler.bin", handoff)
        output = io.StringIO()
        with redirect_stdout(output):
            exec(compile(handoff, "<Colab deployment handoff>", "exec"), {
                "Path": Path, "MODEL_OUTPUT": Path("/models/mt5_native70.onnx"),
                "SCALER_OUTPUT": Path("/models/scaler.bin"),
            })
        printed = output.getvalue()
        self.assertIn('#resource "Resources\\\\model.onnx" as uchar model_resource[]', printed)
        self.assertIn("ArrayCopy(g_onnxModel, model_resource)", printed)
        self.assertIn("before ValidateInputs()", printed)
        self.assertNotIn("verify/add", handoff)
        self.assertNotIn("files.download", handoff)
        self.assertNotIn("shutil.copy", handoff)

        ea = (PYTHON_DIR.parent / "MultiStrategyAutonomousEA.mq5").read_text(encoding="utf-8")
        self.assertIn('#resource "Resources\\\\model.onnx" as uchar model_resource[]', ea)
        self.assertNotIn('#resource "Resources\\\\model.onnx" model_resource', ea)
        self.assertLess(ea.index("ArrayCopy(g_onnxModel, model_resource);"), ea.index("if(!ValidateInputs())"))


if __name__ == "__main__":
    unittest.main()
