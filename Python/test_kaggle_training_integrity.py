"""Kaggle wrapper and canonical training-integrity regression checks."""

import ast
import json
import os
import subprocess
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest.mock import Mock, call, patch

import numpy as np
import onnx
import onnxruntime as ort
import torch
from onnx import TensorProto

from data_pipeline import _lag, _split_arrays, prepare_sequences, triple_barrier_labels_with_ends
from models import PatchTST, SequenceMLP, iTransformer
import train_model
import validate_model


PYTHON_DIR = Path(__file__).resolve().parent
NOTEBOOK_PATH = PYTHON_DIR / "EA_Model_Training_Kaggle.ipynb"


def notebook_code():
    notebook = json.loads(NOTEBOOK_PATH.read_text(encoding="utf-8"))
    return [
        "".join(cell.get("source", []))
        for cell in notebook["cells"]
        if cell.get("cell_type") == "code"
    ]


def find_code(marker):
    matches = [source for source in notebook_code() if marker in source]
    if len(matches) != 1:
        raise AssertionError(f"Expected one code cell containing {marker!r}, found {len(matches)}")
    return matches[0]


def canonical_tree(filename):
    path = PYTHON_DIR / filename
    return ast.parse(path.read_text(encoding="utf-8"), filename=str(path))


class KaggleTrainingIntegrityTests(unittest.TestCase):
    def test_canonical_requirements_include_onnxscript_exporter_dependency(self):
        requirements = (PYTHON_DIR / "requirements.txt").read_text(encoding="utf-8").splitlines()
        self.assertIn("onnxscript>=0.6.2", requirements)

    def test_canonical_requirements_are_not_hidden_by_gitignore(self):
        result = subprocess.run(
            ["git", "check-ignore", "--no-index", "Python/requirements.txt"],
            cwd=PYTHON_DIR.parent,
            capture_output=True,
            text=True,
        )
        self.assertNotEqual(result.returncode, 0)

    def test_kaggle_installs_and_imports_onnxscript_before_training(self):
        sources = notebook_code()
        dependency_index = next(
            index for index, source in enumerate(sources)
            if "Canonical requirements installed." in source
        )
        training_index = next(
            index for index, source in enumerate(sources)
            if "training_command = [" in source
        )
        self.assertLess(dependency_index, training_index)

        check_call = Mock()
        exporter_dependency = types.ModuleType("onnxscript")
        exporter_dependency.__version__ = "0.6.2"
        namespace = {
            "sys": sys,
            "subprocess": types.SimpleNamespace(check_call=check_call),
            "Path": Path,
            "PROJECT_DIR": Path("/project"),
        }
        with patch.dict(sys.modules, {"onnxscript": exporter_dependency}):
            exec(compile(sources[dependency_index], "<Kaggle dependencies>", "exec"), namespace)

        self.assertEqual(check_call.call_args_list, [
            call([
                sys.executable, "-m", "pip", "install", "-q",
                "-r", str(Path("/project") / "requirements.txt"),
            ]),
            call([sys.executable, "-m", "pip", "install", "-q", "onnxscript>=0.6.2"]),
        ])
        self.assertIs(namespace["onnxscript"], exporter_dependency)

    def test_kaggle_preflights_real_exporter_contract_before_training(self):
        sources = notebook_code()
        dependency_index = next(
            index for index, source in enumerate(sources)
            if "Canonical requirements installed." in source
        )
        preflight_index = next(
            index for index, source in enumerate(sources)
            if "Native ONNX exporter preflight failed" in source
        )
        training_index = next(
            index for index, source in enumerate(sources)
            if "training_command = [" in source
        )
        self.assertLess(dependency_index, preflight_index)
        self.assertLess(preflight_index, training_index)

        class PreflightModel(torch.nn.Module):
            def __init__(self, seq_len, n_features):
                super().__init__()
                self.head = torch.nn.Linear(n_features, 3)

            def forward(self, features):
                return self.head(features.mean(dim=1))

        model_module = types.ModuleType("models")
        model_module.SequenceMLP = PreflightModel
        model_module.PatchTST = PreflightModel
        model_module.iTransformer = PreflightModel
        trainer_module = types.ModuleType("train_model")
        trainer_module.export_onnx = train_model.export_onnx
        with tempfile.TemporaryDirectory() as directory, patch.dict(
            sys.modules,
            {"models": model_module, "train_model": trainer_module},
        ):
            namespace = {"Path": Path, "MODEL_DIR": Path(directory)}
            exec(compile(sources[preflight_index], "<Kaggle exporter preflight>", "exec"), namespace)
            self.assertEqual(list(Path(directory).iterdir()), [])

    def test_wrapper_locates_canonical_cells_by_unique_markers(self):
        setup = find_code("PROJECT_DIR = Path(")
        preflight = find_code("from data_pipeline import verify_native_export")
        invocation = find_code("training_command = [")
        handoff = find_code("DEPLOYMENT HANDOFF")
        for source in (setup, preflight, invocation, handoff):
            compile(source, "<Kaggle wrapper>", "exec")
        self.assertIn(
            '/kaggle/input/datasets/magmastormy/mt-training-native70-project', setup
        )
        self.assertIn(
            '/kaggle/input/datasets/magmastormy/mt5-aitraining-native-70-27112026', setup
        )
        self.assertIn("if (PROJECT_DIR / \"Python\" / \"train_model.py\").is_file():", setup)
        self.assertIn("PROJECT_DIR = PROJECT_DIR / \"Python\"", setup)
        self.assertIn('"train_model.py", "data_pipeline.py", "models.py"', setup)
        self.assertIn("verify_native_export(NATIVE_EXPORT_DIR)", preflight)
        self.assertIn("MANUAL REVIEW REQUIRED", handoff)
        self.assertIn("Resources/model.onnx", handoff)
        self.assertIn("Resources/scaler.bin", handoff)
        all_code = "\n".join(notebook_code())
        self.assertNotIn("--force-export", all_code)
        self.assertNotIn("files.download", all_code)
        self.assertNotIn("shutil.copy", all_code)

    def test_wrapper_resolves_python_child_of_mounted_project_dataset(self):
        setup = find_code("PROJECT_DIR = Path(")
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            project_root = root / "project"
            python_dir = project_root / "Python"
            export_dir = root / "export"
            python_dir.mkdir(parents=True)
            export_dir.mkdir()
            (export_dir / "manifest.json").write_text("{}", encoding="utf-8")
            for name in (
                "train_model.py", "data_pipeline.py", "models.py",
                "validate_model.py", "train_common.py", "safe_pickle.py", "requirements.txt",
            ):
                (python_dir / name).write_text("", encoding="utf-8")
            namespace = {
                "os": os,
                "sys": sys,
                "Path": Path,
                "torch": torch,
            }
            environment = {
                "PROJECT_DIR": str(project_root),
                "NATIVE_EXPORT_DIR": str(export_dir),
                "MODEL_DIR": str(root / "models"),
                "DEVICE": "cpu",
            }
            with patch.dict(os.environ, environment, clear=False):
                exec(compile(setup, "<Kaggle setup>", "exec"), namespace)
            self.assertEqual(namespace["PROJECT_DIR"], python_dir.resolve())
            self.assertEqual(namespace["NATIVE_EXPORT_DIR"], export_dir.resolve())

    def test_wrapper_resolves_native_export_child_of_mounted_dataset(self):
        setup = find_code("PROJECT_DIR = Path(")
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            project_dir = root / "project"
            export_root = root / "export"
            export_dir = export_root / "AITraining_Native70"
            project_dir.mkdir()
            export_dir.mkdir(parents=True)
            (export_dir / "manifest.json").write_text("{}", encoding="utf-8")
            for name in (
                "train_model.py", "data_pipeline.py", "models.py",
                "validate_model.py", "train_common.py", "safe_pickle.py", "requirements.txt",
            ):
                (project_dir / name).write_text("", encoding="utf-8")
            namespace = {
                "os": os,
                "sys": sys,
                "Path": Path,
                "torch": torch,
            }
            environment = {
                "PROJECT_DIR": str(project_dir),
                "NATIVE_EXPORT_DIR": str(export_root),
                "MODEL_DIR": str(root / "models"),
                "DEVICE": "cpu",
            }
            with patch.dict(os.environ, environment, clear=False):
                exec(compile(setup, "<Kaggle setup>", "exec"), namespace)
            self.assertEqual(namespace["NATIVE_EXPORT_DIR"], export_dir.resolve())

    def test_wrapper_invokes_native_manifest_trainer_with_60x70_contract(self):
        source = find_code("training_command = [")
        check_call = Mock()
        namespace = {
            "sys": sys, "Path": Path,
            "subprocess": types.SimpleNamespace(check_call=check_call),
            "PROJECT_DIR": Path("/kaggle/working/project"),
            "NATIVE_EXPORT_DIR": Path("/kaggle/input/ea-training-data/AITraining_Native70"),
            "MODEL_OUTPUT": Path("/kaggle/working/models/mt5_native70.onnx"),
            "SCALER_OUTPUT": Path("/kaggle/working/models/scaler.bin"),
            "DEVICE": "cuda",
            "ACCELERATOR_ARGS": [],
        }
        exec(compile(source, "<Kaggle trainer invocation>", "exec"), namespace)
        command = namespace["training_command"]
        self.assertEqual(command[command.index("--manifest") + 1], str(namespace["NATIVE_EXPORT_DIR"]))
        self.assertEqual(command[command.index("--deployment-target") + 1], "mt5-onnx")
        self.assertEqual(command[command.index("--seq-len") + 1], "60")
        self.assertNotIn("--force-export", command)
        check_call.assert_called_once_with(command, cwd=str(namespace["PROJECT_DIR"]))

    def test_wrapper_prefers_canonical_manifest_verifier(self):
        verifier = Mock(return_value={"status": "partial", "rows": 12})
        module = types.ModuleType("data_pipeline")
        module.verify_native_export = verifier
        namespace = {"Path": Path, "NATIVE_EXPORT_DIR": Path("/native/export")}
        with patch.dict(sys.modules, {"data_pipeline": module}):
            exec(compile(find_code("from data_pipeline import verify_native_export"), "<preflight>", "exec"), namespace)
        verifier.assert_called_once_with(Path("/native/export"))
        self.assertEqual(namespace["manifest_report"]["verification"], "canonical verify_native_export")

    def test_canonical_lags_never_wrap_future_rows(self):
        values = np.array([4.0, 5.0, 6.0])
        np.testing.assert_array_equal(_lag(values, 1), [0.0, 4.0, 5.0])
        np.testing.assert_array_equal(_lag(values, 3), [0.0, 0.0, 0.0])
        np.testing.assert_array_equal(_lag(values, 0), values)

    def test_canonical_same_bar_double_touch_is_conservative_and_records_end(self):
        labels, ends = triple_barrier_labels_with_ends(
            close=np.array([100.0, 100.0, 100.0, 100.0]),
            high=np.array([100.0, 102.0, 100.0, 100.0]),
            low=np.array([100.0, 98.0, 100.0, 100.0]),
            atr=np.ones(4), k=1.0, vertical_bars=2,
        )
        self.assertEqual(int(labels[0]), -1)
        self.assertEqual(int(ends[0]), 1)

    def test_canonical_sequences_share_feature_label_return_and_event_index(self):
        features = np.arange(6, dtype=np.float32).reshape(6, 1)
        labels = np.array([-1, 0, 1, 1, 0, -1], dtype=np.int8)
        timestamps = np.arange(6).astype("datetime64[s]")
        X, y, weights, returns, event_times, end_times = prepare_sequences(
            features, labels, np.array([0.25], dtype=np.float32),
            np.array([0.04], dtype=np.float32), timestamps,
            seq_len=3, sample_indices=np.array([3]), label_end_indices=np.array([4]),
        )
        np.testing.assert_array_equal(X[0, :, 0], [1.0, 2.0, 3.0])
        np.testing.assert_array_equal(y, [2])
        np.testing.assert_array_equal(weights, [0.25])
        np.testing.assert_allclose(returns, [0.04])
        np.testing.assert_array_equal(event_times, timestamps[[3]])
        np.testing.assert_array_equal(end_times, timestamps[[4]])

    def test_canonical_split_is_global_chronological_and_purges_actual_label_ends(self):
        count = 120
        order = np.arange(count - 1, -1, -1)
        timestamps = order.astype("datetime64[s]")
        label_ends = timestamps + np.timedelta64(5, "s")
        train, val, test = _split_arrays(
            np.arange(count * 2, dtype=np.float32).reshape(count, 1, 2),
            np.arange(count) % 3, np.ones(count), np.zeros(count),
            timestamps, label_ends, train_ratio=0.60, val_ratio=0.20,
        )
        for earlier, later in ((train, val), (val, test)):
            self.assertLess(max(earlier[4]), min(later[4]))
            self.assertTrue(np.all(earlier[5] < min(later[4])))
        all_times = np.concatenate([split[4] for split in (train, val, test)])
        np.testing.assert_array_equal(all_times, np.sort(all_times))
        self.assertNotIn(np.datetime64("1970-01-01T00:01:11", "s"), train[4])
        self.assertNotIn(np.datetime64("1970-01-01T00:01:35", "s"), val[4])

    def test_canonical_validator_scales_raw_fold_test_features_and_fails_closed(self):
        features = np.arange(18, dtype=np.float32).reshape(9, 1, 2) * 100.0
        timestamps = np.arange(9).astype("datetime64[s]")
        returns = np.zeros(9, dtype=np.float32)
        captured = []
        scalers = []

        class FakeSession:
            def get_inputs(self):
                return [types.SimpleNamespace(name="features")]

            def run(self, _outputs, feed):
                captured.append(feed["features"].copy())
                return [np.zeros((len(feed["features"]), 3), dtype=np.float32)]

        def fold_artifact(_fold, train_idx):
            scaler = validate_model.fit_fold_feature_scaler(features, train_idx)
            scalers.append(scaler)
            return "fold.onnx", scaler

        with patch.object(validate_model, "ort", types.SimpleNamespace(InferenceSession=lambda _path: FakeSession())):
            result = validate_model.run_cpcv(
                X=features, bar_returns=returns, timestamps=timestamps,
                label_end_timestamps=timestamps, fold_model_path=fold_artifact,
                n_splits=3, annualization=1.0,
            )
        folds = validate_model.cpcv_folds(
            timestamps.astype(np.int64), timestamps.astype(np.int64), n_splits=3
        )
        self.assertEqual(len(captured), len(folds))
        for (_, test_idx), scaler, batch in zip(folds, scalers, captured):
            expected = validate_model.transform_fold_features(features[test_idx], scaler)
            np.testing.assert_allclose(batch, expected)
        self.assertFalse(result["deploy_gate"])
        self.assertEqual(result["p10_sr"], 0.0)

    def test_canonical_selection_and_gate_exclude_holdout_and_never_force_export(self):
        tree = canonical_tree("train_model.py")
        functions = {node.name: node for node in tree.body if isinstance(node, ast.FunctionDef)}
        candidate = functions["train_candidate"]
        self.assertNotIn("test_split", [argument.arg for argument in candidate.args.args])
        metric_calls = [
            node for node in ast.walk(candidate)
            if isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and node.func.id == "compute_ic"
        ]
        self.assertEqual(len(metric_calls), 1)
        self.assertEqual(metric_calls[0].args[1].id, "val_loader")

        main = functions["main"]
        holdout_calls = [
            node for node in ast.walk(main)
            if isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and node.func.id == "compute_ic"
        ]
        self.assertEqual(len(holdout_calls), 1)
        self.assertEqual(holdout_calls[0].args[1].id, "test_loader")
        selection = next(
            node for node in ast.walk(main)
            if isinstance(node, ast.If) and isinstance(node.test, ast.Compare)
            and isinstance(node.test.left, ast.Name) and node.test.left.id == "val_ic"
            and isinstance(node.test.comparators[0], ast.Name)
            and node.test.comparators[0].id == "best_val_ic"
        )
        self.assertLess(selection.lineno, holdout_calls[0].lineno)
        gate = next(
            node for node in main.body if isinstance(node, ast.Assign)
            and any(isinstance(target, ast.Name) and target.id == "deploy_ok" for target in node.targets)
        )
        self.assertEqual(ast.unparse(gate.value), "best_val_ic >= args.min_val_ic and cpcv['deploy_gate']")
        self.assertNotIn("best_test_ic", ast.unparse(gate.value))
        self.assertNotIn("--force-export", "\n".join(notebook_code()))

    def test_canonical_export_matches_native_graph_and_runtime_contract(self):
        models = {
            "mlp": SequenceMLP(seq_len=60, n_features=70),
            "patchtst": PatchTST(seq_len=60, n_features=70),
            "itransformer": iTransformer(seq_len=60, n_features=70),
        }
        with tempfile.TemporaryDirectory() as directory:
            for name, model in models.items():
                with self.subTest(model=name):
                    output = Path(directory) / f"{name}.onnx"
                    train_model.export_onnx(model, seq_len=60, n_feat=70, path=str(output))
                    # MT5 embeds one resource buffer: no external-weight sidecar allowed.
                    self.assertEqual(sorted(p.name for p in Path(directory).iterdir() if p.name.startswith(name)),
                                     [f"{name}.onnx"])
                    graph = onnx.load(output, load_external_data=False)
                    self.assertFalse(any(
                        init.data_location == TensorProto.EXTERNAL for init in graph.graph.initializer
                    ))
                    onnx.checker.check_model(graph)
                    self.assertEqual([dim.dim_value for dim in graph.graph.input[0].type.tensor_type.shape.dim], [1, 60, 70])
                    self.assertEqual([dim.dim_value for dim in graph.graph.output[0].type.tensor_type.shape.dim], [1, 3])
                    self.assertEqual(graph.graph.input[0].type.tensor_type.elem_type, TensorProto.FLOAT)
                    self.assertEqual(graph.graph.output[0].type.tensor_type.elem_type, TensorProto.FLOAT)
                    default_opset = next(item for item in graph.opset_import if item.domain in ("", "ai.onnx"))
                    self.assertEqual(default_opset.version, 18)

                    session = ort.InferenceSession(str(output), providers=["CPUExecutionProvider"])
                    result = session.run(None, {"input": np.zeros((1, 60, 70), dtype=np.float32)})[0]
                    self.assertEqual(result.shape, (1, 3))
                    self.assertTrue(np.isfinite(result).all())

    def test_export_uses_cpu_copy_and_leaves_trained_model_untouched(self):
        model = PatchTST(seq_len=60, n_features=70).train()
        before = {k: v.clone() for k, v in model.state_dict().items()}
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "patchtst.onnx"
            train_model.export_onnx(model, seq_len=60, n_feat=70, path=str(output))
            probe = np.random.default_rng(7).standard_normal((1, 60, 70)).astype(np.float32)
            session = ort.InferenceSession(str(output), providers=["CPUExecutionProvider"])
            onnx_logits = session.run(None, {"input": probe})[0]
        self.assertTrue(model.training, "export must not flip the caller's model into eval mode")
        for key, value in model.state_dict().items():
            self.assertTrue(torch.equal(before[key], value), key)
        with torch.no_grad():
            torch_logits = model.eval()(torch.from_numpy(probe)).numpy()
        np.testing.assert_allclose(onnx_logits, torch_logits, atol=1e-4, rtol=1e-3)

    @unittest.skipUnless(torch.cuda.is_available(), "CUDA-resident export regression needs a GPU")
    def test_export_accepts_cuda_resident_model(self):
        model = PatchTST(seq_len=60, n_features=70).to("cuda")
        with tempfile.TemporaryDirectory() as directory:
            train_model.export_onnx(model, seq_len=60, n_feat=70, path=str(Path(directory) / "m.onnx"))
        self.assertEqual(next(model.parameters()).device.type, "cuda")

    def _tiny_split(self, rows, seed):
        rng = np.random.default_rng(seed)
        return (
            rng.standard_normal((rows, 60, 70)).astype(np.float32),
            np.arange(rows) % 3,
            np.ones(rows, dtype=np.float32),
            rng.standard_normal(rows).astype(np.float32) * 0.01,
        )

    def test_train_candidate_records_epoch_history_and_honours_patience(self):
        torch.manual_seed(0)
        history = []
        metadata = types.SimpleNamespace(annualization=252.0)
        with patch.object(train_model, "compute_ic", side_effect=[0.3, 0.1, 0.05, 0.2]):
            best_ic, _ = train_model.train_candidate(
                name="mlp", model=SequenceMLP(seq_len=60, n_features=70),
                train_split=self._tiny_split(24, 1), val_split=self._tiny_split(9, 2),
                metadata=metadata, epochs=10, batch_size=8, lr=1e-3, weight_decay=0.0,
                device="cpu", patience_limit=2, history=history,
            )
        self.assertEqual(best_ic, 0.3)
        self.assertEqual([row["epoch"] for row in history], [1, 2, 3])
        self.assertEqual([row["improved"] for row in history], [True, False, False])
        for row in history:
            self.assertEqual(
                set(row), {"epoch", "loss", "val_ic", "best_val_ic", "lr", "seconds", "improved"}
            )
            self.assertTrue(np.isfinite(row["loss"]))

    def test_recovery_checkpoint_round_trips_selected_weights(self):
        model = PatchTST(seq_len=60, n_features=70)
        metadata = types.SimpleNamespace(seq_len=60, n_features=70)
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "m.selected.pt"
            train_model.save_recovery_checkpoint(path, model, "patchtst", metadata, {"val_ic": np.float64(0.15)})
            payload = torch.load(path, weights_only=False)
        restored = PatchTST(seq_len=60, n_features=70)
        restored.load_state_dict(payload["state_dict"])
        self.assertEqual(payload["model_name"], "patchtst")
        self.assertEqual(payload["val_ic"], 0.15)
        for key, value in model.state_dict().items():
            self.assertTrue(torch.equal(value, restored.state_dict()[key]), key)

    def test_cli_records_failure_in_run_summary_and_reraises(self):
        with tempfile.TemporaryDirectory() as directory:
            summary_path = Path(directory) / "m.onnx.run_summary.json"

            def failing_main():
                train_model._ACTIVE_RUN.update(
                    path=summary_path, summary={"status": "selected"}, started=0.0,
                )
                raise RuntimeError("export exploded")

            with patch.object(train_model, "main", failing_main):
                with self.assertRaisesRegex(RuntimeError, "export exploded"):
                    train_model.run_cli()
            summary = json.loads(summary_path.read_text(encoding="utf-8"))
        self.assertEqual(summary["status"], "failed")
        self.assertIn("export exploded", summary["error"])

    def test_cli_keeps_gate_failed_status(self):
        with tempfile.TemporaryDirectory() as directory:
            summary_path = Path(directory) / "s.json"

            def gated_main():
                train_model._ACTIVE_RUN.update(
                    path=summary_path, summary={"status": "gate_failed"}, started=0.0,
                )
                raise SystemExit("Deployment gate failed")

            with patch.object(train_model, "main", gated_main), self.assertRaises(SystemExit):
                train_model.run_cli()
            self.assertEqual(json.loads(summary_path.read_text(encoding="utf-8"))["status"], "gate_failed")

    def test_notebook_report_and_bundle_cells_package_model_dir(self):
        import zipfile
        import matplotlib
        matplotlib.use("Agg")
        with tempfile.TemporaryDirectory() as directory:
            model_dir = Path(directory) / "models"
            model_dir.mkdir()
            model_output = model_dir / "mt5_native70.onnx"
            model_output.write_bytes(b"onnx")
            (model_dir / "scaler.bin").write_bytes(b"scaler")
            (model_dir / ".training-stage-x").mkdir()
            (model_dir / ".training-stage-x" / "partial.onnx").write_bytes(b"partial")
            train_model.write_run_summary(Path(str(model_output) + ".run_summary.json"), {
                "status": "exported", "selected": "patchtst",
                "data": {"train": 1, "val": 1, "test": 1, "train_class_counts": [1, 1, 1]},
                "candidates": {"patchtst": {
                    "best_val_ic": 0.1, "best_epoch": 1, "epochs_run": 1, "seconds": 1.0,
                    "history": [{"epoch": 1, "val_ic": 0.1}],
                }},
                "holdout_test_ic": 0.05,
            })
            namespace = {"Path": Path, "MODEL_DIR": model_dir, "MODEL_OUTPUT": model_output}
            exec(compile(find_code("RUN_SUMMARY = Path("), "<report>", "exec"), namespace)
            exec(compile(find_code("ARTIFACT BUNDLE"), "<bundle>", "exec"), namespace)
            bundle = namespace["BUNDLE"]
            self.assertEqual(bundle.parent, Path(directory))
            with zipfile.ZipFile(bundle) as archive:
                names = set(archive.namelist())
                sums = archive.read("SHA256SUMS.txt").decode()
        self.assertIn("mt5_native70.onnx", names)
        self.assertIn("scaler.bin", names)
        self.assertIn("mt5_native70.onnx.run_summary.json", names)
        self.assertIn("val_ic_curves.png", names)
        self.assertNotIn(".training-stage-x/partial.onnx", names)
        self.assertIn("scaler.bin", sums)

    def test_cpcv_scoring_honours_fixed_batch_onnx_contract(self):
        model = SequenceMLP(seq_len=60, n_features=70)
        X = np.random.default_rng(3).standard_normal((7, 60, 70)).astype(np.float32)
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "m.onnx"
            train_model.export_onnx(model, seq_len=60, n_feat=70, path=str(path))
            session = ort.InferenceSession(str(path), providers=["CPUExecutionProvider"])
            self.assertEqual(session.get_inputs()[0].shape[0], 1)
            logits = validate_model.run_onnx_rows(session, "input", X)
        with torch.no_grad():
            expected = model.eval()(torch.from_numpy(X)).numpy()
        np.testing.assert_allclose(logits, expected, atol=1e-4, rtol=1e-3)
        with self.assertRaisesRegex(ValueError, "no test rows"):
            validate_model.run_onnx_rows(session, "input", X[:0])

    def test_multi_gpu_device_resolution(self):
        self.assertEqual(train_model.resolve_train_devices("cuda", "off", 0), ("off", ["cuda"]))
        self.assertEqual(train_model.resolve_train_devices("cpu", "pool", 2), ("pool", ["cpu", "cpu"]))
        self.assertEqual(train_model.resolve_train_devices("cpu", "ddp", 1), ("off", ["cpu"]))
        with patch.object(torch.cuda, "device_count", return_value=2):
            self.assertEqual(
                train_model.resolve_train_devices("cuda", "pool", 0), ("pool", ["cuda:0", "cuda:1"])
            )
            self.assertEqual(train_model.resolve_train_devices("cuda", "ddp", 5)[1], ["cuda:0", "cuda:1"])
        with self.assertRaisesRegex(ValueError, "TPU"):
            train_model.resolve_train_devices("xla:0", "pool", 0)

    def test_tpu_request_without_torch_xla_fails_closed(self):
        with patch.dict(sys.modules, {"torch_xla": None, "torch_xla.core": None,
                                      "torch_xla.core.xla_model": None}):
            with self.assertRaisesRegex(RuntimeError, "torch_xla"):
                train_model.resolve_device("tpu")

    def test_device_pool_trains_independent_jobs_on_two_workers(self):
        with tempfile.TemporaryDirectory() as directory:
            work = Path(directory)
            args = types.SimpleNamespace(epochs=1, batch_size=8, lr=1e-3, weight_decay=0.0, patience=5)
            metadata = types.SimpleNamespace(annualization=252.0, seq_len=60, n_features=70)
            train_spec = {"paths": train_model._save_arrays(work, "train", self._tiny_split(16, 1))}
            val_spec = {"paths": train_model._save_arrays(work, "val", self._tiny_split(9, 2))}
            jobs = [
                train_model._make_job(
                    name, SequenceMLP(seq_len=60, n_features=70), work, train_spec, val_spec,
                    args, metadata, seed=index, export_path=work / f"{name}.onnx",
                )
                for index, name in enumerate(("a", "b"))
            ]
            results = train_model.run_device_pool(jobs, ["cpu", "cpu"])
            self.assertEqual(set(results), {"a", "b"})
            for name, result in results.items():
                self.assertEqual(len(result["history"]), 1)
                state = torch.load(result["result_path"], weights_only=True)
                restored = SequenceMLP(seq_len=60, n_features=70)
                restored.load_state_dict(state)
                self.assertTrue((work / f"{name}.onnx").is_file())

    def test_kaggle_setup_selects_pool_for_dual_gpu_and_forwards_flags(self):
        setup = find_code("PROJECT_DIR = Path(")
        self.assertIn("*ACCELERATOR_ARGS", find_code("training_command = ["))
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            project_dir = root / "project"
            export_dir = root / "export"
            project_dir.mkdir()
            export_dir.mkdir()
            (export_dir / "manifest.json").write_text("{}", encoding="utf-8")
            for name in (
                "train_model.py", "data_pipeline.py", "models.py",
                "validate_model.py", "train_common.py", "safe_pickle.py", "requirements.txt",
            ):
                (project_dir / name).write_text("", encoding="utf-8")
            environment = {
                "PROJECT_DIR": str(project_dir), "NATIVE_EXPORT_DIR": str(export_dir),
                "MODEL_DIR": str(root / "models"), "DEVICE": "auto",
            }
            cases = (("auto", 2, ["--multi-gpu", "pool"]), ("ddp", 2, ["--multi-gpu", "ddp"]),
                     ("auto", 1, []), ("off", 2, []))
            for multi_gpu, gpu_count, expected in cases:
                with self.subTest(multi_gpu=multi_gpu, gpus=gpu_count), patch.dict(
                    os.environ, {**environment, "MULTI_GPU": multi_gpu}, clear=False,
                ), patch.object(torch.cuda, "is_available", return_value=True), patch.object(
                    torch.cuda, "device_count", return_value=gpu_count,
                ), patch.object(torch.cuda, "get_device_name", return_value="Tesla T4"):
                    namespace = {"os": os, "sys": sys, "Path": Path, "torch": torch}
                    exec(compile(setup, "<Kaggle setup>", "exec"), namespace)
                    self.assertEqual(namespace["DEVICE"], "cuda")
                    self.assertEqual(namespace["ACCELERATOR_ARGS"], expected)
            with patch.dict(os.environ, {**environment, "MULTI_GPU": "ddp"}, clear=False), patch.object(
                torch.cuda, "is_available", return_value=True,
            ), patch.object(torch.cuda, "device_count", return_value=1):
                with self.assertRaisesRegex(RuntimeError, "needs at least 2"):
                    exec(compile(setup, "<Kaggle setup>", "exec"), {"os": os, "sys": sys, "Path": Path, "torch": torch})

    def test_export_fails_closed_on_parity_mismatch(self):
        model = SequenceMLP(seq_len=60, n_features=70)
        real_session = ort.InferenceSession

        class DriftingSession:
            def __init__(self, *args, **kwargs):
                self._inner = real_session(*args, **kwargs)

            def run(self, *args, **kwargs):
                return [out + 1.0 for out in self._inner.run(*args, **kwargs)]

        with tempfile.TemporaryDirectory() as directory, patch.object(ort, "InferenceSession", DriftingSession):
            with self.assertRaisesRegex(RuntimeError, "parity failed"):
                train_model.export_onnx(model, seq_len=60, n_feat=70, path=str(Path(directory) / "m.onnx"))


if __name__ == "__main__":
    unittest.main()
