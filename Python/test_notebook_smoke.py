"""Smoke contracts for the thin native-manifest notebook wrappers.

These checks compile and exercise wrapper cells with mocked platform/trainer calls.
They do not run hosted platforms, full model training, or deployment.
"""

import ast
import builtins
import importlib.util
import json
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest.mock import Mock, patch


PYTHON_DIR = Path(__file__).resolve().parent
NOTEBOOK_NAMES = (
    "train_all_models_colab.ipynb",
    "EA_Model_Training_Kaggle.ipynb",
    "Multi_Mt5_Colab_Notebook.ipynb",
)
DUPLICATED_IMPLEMENTATION_NAMES = {
    "build_feature_matrix",
    "triple_barrier_labels",
    "triple_barrier_labels_with_ends",
    "prepare_sequences",
    "_split_arrays",
    "_scale_splits",
    "fit_fold_feature_scaler",
    "transform_fold_features",
    "purged_time_split_indices",
    "run_cpcv",
    "train_candidate",
    "export_onnx",
    "instantiate_models",
    "SequenceMLP",
    "PatchTST",
    "iTransformer",
}


def load_notebook(name):
    return json.loads((PYTHON_DIR / name).read_text(encoding="utf-8"))


def cell_source(cell):
    return "".join(cell.get("source", []))


def code_cells(notebook):
    return [(index, cell_source(cell)) for index, cell in enumerate(notebook["cells"]) if cell["cell_type"] == "code"]


def find_code(notebook, marker):
    matches = [source for _, source in code_cells(notebook) if marker in source]
    if len(matches) != 1:
        raise AssertionError(f"Expected one code cell containing {marker!r}, found {len(matches)}")
    return matches[0]


def strip_notebook_magics(source):
    return "\n".join(line for line in source.splitlines() if not line.lstrip().startswith(("!", "%")))


def execute_cell(source, namespace):
    exec(compile(strip_notebook_magics(source), "<notebook cell>", "exec"), namespace)


class NotebookWrapperSmokeTests(unittest.TestCase):
    def test_generator_is_the_source_of_the_colab_notebook(self):
        spec = importlib.util.spec_from_file_location("write_colab", PYTHON_DIR / "write_colab.py")
        module = importlib.util.module_from_spec(spec)
        assert spec.loader is not None
        spec.loader.exec_module(module)
        self.assertEqual(module.notebook, load_notebook("train_all_models_colab.ipynb"))

    def test_all_notebook_code_cells_compile_after_magics_are_stripped(self):
        for name in NOTEBOOK_NAMES:
            for index, source in code_cells(load_notebook(name)):
                with self.subTest(notebook=name, cell=index):
                    ast.parse(strip_notebook_magics(source), filename=f"{name}:cell-{index}")

    def test_wrappers_use_only_the_canonical_native_trainer_contract(self):
        required_tokens = (
            "--manifest", "--deployment-target", "mt5-onnx", "--seq-len", "60",
            "--model", "ensemble", "--epochs", "60", "--batch-size", "64",
            "--scaler-output", "verify_native_export",
        )
        for name in NOTEBOOK_NAMES:
            notebook = load_notebook(name)
            all_code = "\n".join(source for _, source in code_cells(notebook))
            definitions = set()
            for _, source in code_cells(notebook):
                tree = ast.parse(strip_notebook_magics(source))
                definitions.update(
                    node.name for node in ast.walk(tree)
                    if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef))
                )
            with self.subTest(notebook=name):
                for token in required_tokens:
                    self.assertIn(token, all_code)
                self.assertNotIn("--force-export", all_code)
                self.assertNotIn("git clone", all_code)
                self.assertNotIn("YOUR_USER", all_code)
                self.assertNotIn("np." + "roll(", all_code)
                self.assertFalse(
                    definitions & DUPLICATED_IMPLEMENTATION_NAMES,
                    f"Duplicated trainer internals: {sorted(definitions & DUPLICATED_IMPLEMENTATION_NAMES)}",
                )

    def test_trainer_invocations_are_exact_and_never_use_a_shell(self):
        expected = [
            sys.executable, str(Path("/project") / "train_model.py"),
            "--manifest", str(Path("/native/AITraining_Native70")),
            "--deployment-target", "mt5-onnx",
            "--seq-len", "60",
            "--model", "ensemble",
            "--epochs", "60",
            "--batch-size", "64",
            "--device", "cuda",
            "--output", str(Path("/models/mt5_native70.onnx")),
            "--scaler-output", str(Path("/models/scaler.bin")),
        ]
        for name in NOTEBOOK_NAMES:
            source = find_code(load_notebook(name), "training_command = [")
            check_call = Mock()
            namespace = {
                "sys": sys,
                "subprocess": types.SimpleNamespace(check_call=check_call),
                "Path": Path,
                "PROJECT_DIR": Path("/project"),
                "NATIVE_EXPORT_DIR": Path("/native/AITraining_Native70"),
                "MODEL_OUTPUT": Path("/models/mt5_native70.onnx"),
                "SCALER_OUTPUT": Path("/models/scaler.bin"),
                "DEVICE": "cuda",
                "ACCELERATOR_ARGS": [],
            }
            with self.subTest(notebook=name):
                execute_cell(source, namespace)
                self.assertEqual(namespace["training_command"], expected)
                check_call.assert_called_once_with(expected, cwd=str(Path("/project")))
                self.assertNotIn("shell", check_call.call_args.kwargs)

    def test_colab_source_and_export_selection_are_explicit_and_configurable(self):
        notebook = load_notebook("train_all_models_colab.ipynb")
        setup = find_code(notebook, "PROJECT_DIR = Path(")
        self.assertIn('os.environ.get("PROJECT_DIR", "/content/project")', setup)
        self.assertIn('os.environ.get("NATIVE_EXPORT_DIR"', setup)
        self.assertIn("AITraining_Native70", setup)
        self.assertIn("drive.mount", setup)
        self.assertIn("manifest.json", setup)
        self.assertNotIn("clone", setup.lower())

    def test_manifest_preflight_prefers_the_canonical_helper(self):
        source = find_code(load_notebook("train_all_models_colab.ipynb"), "from data_pipeline import verify_native_export")
        verifier = Mock(return_value={"status": "partial", "rows": 12})
        module = types.ModuleType("data_pipeline")
        module.verify_native_export = verifier
        namespace = {"Path": Path, "NATIVE_EXPORT_DIR": Path("/native/export")}
        with patch.dict(sys.modules, {"data_pipeline": module}):
            execute_cell(source, namespace)
        verifier.assert_called_once_with(Path("/native/export"))
        self.assertEqual(namespace["manifest_report"]["verification"], "canonical verify_native_export")

    def test_manifest_fallback_accepts_the_real_native_header_and_rejects_bad_contracts(self):
        header = [
            "symbol", "timeframe", "date", "open", "high", "low", "close", "volume", "spread",
            *[f"feature_{index:02d}" for index in range(70)], "family_id", "asset_class",
        ]
        real_import = builtins.__import__

        def without_data_pipeline(name, *args, **kwargs):
            if name == "data_pipeline":
                raise ImportError("canonical helper unavailable")
            return real_import(name, *args, **kwargs)

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "EURUSD.csv").write_text(",".join(header) + "\n", encoding="utf-8")
            manifest = {
                "schema_version": 1,
                "feature_profile": "mt5-native70",
                "sequence_length": 60,
                "feature_count": 70,
                "status": "complete",
                "symbols_requested": [f"SYMBOL_{index}" for index in range(13)],
                "symbols_missing": [],
                "symbols_without_rows": [],
                "symbols_incomplete": [],
                "max_dataset_bytes": 40_000_000_000,
            }
            (root / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
            for name in NOTEBOOK_NAMES:
                source = find_code(load_notebook(name), "def simple_native_manifest_preflight")
                namespace = {"Path": Path, "NATIVE_EXPORT_DIR": root}
                with self.subTest(notebook=name):
                    with patch("builtins.__import__", side_effect=without_data_pipeline):
                        execute_cell(source, namespace)
                    self.assertIn("simple JSON/header preflight", namespace["manifest_report"]["verification"])

            source = find_code(load_notebook("train_all_models_colab.ipynb"), "def simple_native_manifest_preflight")
            manifest["feature_count"] = 57
            (root / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
            namespace = {"Path": Path, "NATIVE_EXPORT_DIR": root}
            with patch("builtins.__import__", side_effect=without_data_pipeline):
                with self.assertRaisesRegex(ValueError, "feature count 70"):
                    execute_cell(source, namespace)

            manifest["feature_count"] = 70
            manifest["max_dataset_bytes"] = 1
            (root / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
            with patch("builtins.__import__", side_effect=without_data_pipeline):
                with self.assertRaisesRegex(ValueError, "declared byte cap"):
                    execute_cell(source, namespace)

    def test_handoff_does_not_validate_promote_or_deploy(self):
        promotion_calls = ("files.download", "shutil.copy", "os.replace", "Path.rename")
        for name in NOTEBOOK_NAMES:
            notebook = load_notebook(name)
            handoff = find_code(notebook, "DEPLOYMENT HANDOFF")
            cells = code_cells(notebook)
            all_code = "\n".join(source for _, source in cells)
            non_preflight_code = "\n".join(
                source for _, source in cells
                if "Native ONNX exporter preflight failed" not in source
            )
            with self.subTest(notebook=name):
                self.assertIn("Resources/model.onnx", handoff)
                self.assertIn("Resources/scaler.bin", handoff)
                self.assertIn("g_onnxModel", handoff)
                self.assertIn("MANUAL REVIEW REQUIRED", handoff)
                for call in promotion_calls:
                    self.assertNotIn(call, all_code)
                self.assertNotIn("InferenceSession", non_preflight_code)
                self.assertNotIn("READY FOR DEPLOYMENT", all_code)
                self.assertNotIn("PIPELINE COMPLETE", all_code)


if __name__ == "__main__":
    unittest.main()
