import ast
import json
import sys
import unittest
from pathlib import Path
from unittest.mock import patch


class TrainModelSelectionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        source_path = Path(__file__).with_name("train_model.py")
        cls.tree = ast.parse(source_path.read_text(encoding="utf-8"))
        cls.functions = {
            node.name: node
            for node in cls.tree.body
            if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef))
        }

    def test_native_manifest_is_an_exclusive_bounded_training_source(self):
        source = Path(__file__).with_name("train_model.py").read_text(encoding="utf-8")
        self.assertIn('source.add_argument("--manifest"', source)
        self.assertIn("iter_native_symbol_frames(", source)
        self.assertIn("max_sequence_bytes=", source)
        self.assertIn("add_mutually_exclusive_group(required=True)", source)

    def test_native70_training_rejects_unverified_csv_input(self):
        import train_model

        argv = [
            "train_model.py", "--csv", "unverified.csv",
            "--deployment-target", "mt5-onnx",
        ]
        with patch.object(sys, "argv", argv), patch.object(
            train_model.pd, "read_csv", side_effect=AssertionError("raw CSV was read")
        ):
            with self.assertRaisesRegex(ValueError, "requires --manifest"):
                train_model.main()

    def test_candidate_training_only_uses_validation_metrics(self):
        candidate = self.functions["train_candidate"]
        argument_names = [argument.arg for argument in candidate.args.args]
        self.assertNotIn("test_split", argument_names)

        metric_calls = [
            node
            for node in ast.walk(candidate)
            if isinstance(node, ast.Call)
            and isinstance(node.func, ast.Name)
            and node.func.id == "compute_ic"
        ]
        self.assertEqual(len(metric_calls), 1)
        self.assertEqual(metric_calls[0].args[1].id, "val_loader")

    def test_holdout_is_evaluated_once_after_validation_selection(self):
        main = self.functions["main"]
        holdout_calls = [
            node
            for node in ast.walk(main)
            if isinstance(node, ast.Call)
            and isinstance(node.func, ast.Name)
            and node.func.id == "compute_ic"
        ]
        self.assertEqual(len(holdout_calls), 1)
        self.assertEqual(holdout_calls[0].args[0].id, "best_model")
        self.assertEqual(holdout_calls[0].args[1].id, "test_loader")

        validation_selection = next(
            node
            for node in ast.walk(main)
            if isinstance(node, ast.If)
            and isinstance(node.test, ast.Compare)
            and isinstance(node.test.left, ast.Name)
            and node.test.left.id == "val_ic"
            and isinstance(node.test.comparators[0], ast.Name)
            and node.test.comparators[0].id == "best_val_ic"
        )
        self.assertLess(validation_selection.lineno, holdout_calls[0].lineno)

    def test_standard_deployment_gate_and_cpcv_exclude_holdout(self):
        source = Path(__file__).with_name("train_model.py").read_text(encoding="utf-8")
        self.assertIn("arrays = raw_train_split", source)
        self.assertIn('deploy_ok = best_val_ic >= args.min_val_ic and cpcv["deploy_gate"]', source)
        self.assertNotIn("deploy_ok = best_test_ic", source)

    def test_standalone_deployment_and_tree_baseline_use_validation(self):
        source = Path(__file__).with_name("mql5_v2.py").read_text(encoding="utf-8")
        self.assertIn("X=raw_train_split[0]", source)
        self.assertIn("deploy_ok = (best_val_ic >= CFG.MIN_IC_THRESHOLD)", source)
        self.assertIn("def train_lightgbm(train_split, val_split, metadata,", source)
        self.assertIn("preds = model.predict(X_va)", source)
        self.assertNotIn("X_te = test_split[0]", source)

    def test_legacy_notebook_candidates_and_cpcv_exclude_holdout(self):
        path = Path(__file__).with_name("Multi_Mt5_Colab_Notebook.ipynb")
        notebook = json.loads(path.read_text(encoding="utf-8"))
        code = "\n".join(
            "".join(cell.get("source", []))
            for cell in notebook["cells"]
            if cell.get("cell_type") == "code"
        )
        training_cell = next(cell for cell in code.split("\n\n") if 'str(PROJECT_DIR / "train_model.py")' in cell)

        self.assertNotIn("def train_candidate", code)
        self.assertNotIn("test_loader", code)
        self.assertNotIn("test_ic", code)
        self.assertIn('"--manifest", str(NATIVE_EXPORT_DIR)', training_cell)
        self.assertIn('"--deployment-target", "mt5-onnx"', training_cell)
        self.assertIn('"--seq-len", "60"', training_cell)
        self.assertNotIn("--force-export", training_cell)
        self.assertIn("subprocess.check_call(training_command", training_cell)
        trainer = Path(__file__).with_name("train_model.py").read_text(encoding="utf-8")
        self.assertIn("arrays = raw_train_split", trainer)
        self.assertIn('deploy_ok = best_val_ic >= args.min_val_ic and cpcv["deploy_gate"]', trainer)

    def test_kaggle_notebook_keeps_holdout_out_of_selection_and_gate(self):
        notebook_path = Path(__file__).with_name("EA_Model_Training_Kaggle.ipynb")
        notebook = json.loads(notebook_path.read_text(encoding="utf-8"))
        cells = [
            "".join(cell.get("source", []))
            for cell in notebook["cells"]
            if cell.get("cell_type") == "code"
        ]
        training_cell = next(cell for cell in cells if 'str(PROJECT_DIR / "train_model.py")' in cell)
        handoff_cell = next(cell for cell in cells if "DEPLOYMENT HANDOFF" in cell)
        code = "\n".join(cells)

        self.assertNotIn("# --- Select best model ---", code)
        self.assertNotIn("def train_candidate", code)
        self.assertNotIn("test_loader", code)
        self.assertNotIn("test_ic", code)
        self.assertNotIn("--force-export", training_cell)
        self.assertIn('"--manifest", str(NATIVE_EXPORT_DIR)', training_cell)
        self.assertIn('"--deployment-target", "mt5-onnx"', training_cell)
        self.assertIn('"--seq-len", "60"', training_cell)
        self.assertLess(cells.index(training_cell), cells.index(handoff_cell))

    def test_standalone_candidate_training_never_reads_holdout(self):
        source_path = Path(__file__).with_name("mql5_v2.py")
        tree = ast.parse(source_path.read_text(encoding="utf-8"))
        candidate = next(
            node
            for node in tree.body
            if isinstance(node, ast.FunctionDef) and node.name == "train_candidate"
        )
        argument_names = [argument.arg for argument in candidate.args.args]
        self.assertNotIn("test_split", argument_names)

        metric_calls = [
            node
            for node in ast.walk(candidate)
            if isinstance(node, ast.Call)
            and isinstance(node.func, ast.Name)
            and node.func.id == "compute_ic"
        ]
        self.assertEqual(len(metric_calls), 1)
        self.assertEqual(metric_calls[0].args[1].id, "val_loader")

    def test_standalone_holdout_is_scored_once_for_selected_model(self):
        source_path = Path(__file__).with_name("mql5_v2.py")
        tree = ast.parse(source_path.read_text(encoding="utf-8"))
        executable_statements = [
            node
            for node in tree.body
            if not isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef))
        ]
        holdout_calls = [
            node
            for statement in executable_statements
            for node in ast.walk(statement)
            if isinstance(node, ast.Call)
            and isinstance(node.func, ast.Name)
            and node.func.id == "compute_ic"
        ]
        self.assertEqual(len(holdout_calls), 1)
        self.assertEqual(holdout_calls[0].args[0].id, "best_model")
        self.assertEqual(holdout_calls[0].args[1].id, "test_loader")

    def test_colab_generator_keeps_holdout_out_of_pytorch_candidates_and_cpcv(self):
        source_path = Path(__file__).with_name("write_colab.py")
        source = source_path.read_text(encoding="utf-8")
        self.assertNotIn("def train_candidate", source)
        self.assertNotIn("test_loader", source)
        self.assertNotIn("test_ic", source)
        generated_path = Path(__file__).with_name("train_all_models_colab.ipynb")
        generated_notebook = json.loads(generated_path.read_text(encoding="utf-8"))
        code_cells = [
            "".join(cell.get("source", []))
            for cell in generated_notebook["cells"]
            if cell.get("cell_type") == "code"
        ]
        code = "\n".join(code_cells)
        training_cell = next(cell for cell in code_cells if "training_command = [" in cell)
        self.assertNotIn("def train_candidate", code)
        self.assertNotIn("test_loader", code)
        self.assertNotIn("test_ic", code)
        self.assertNotIn("X_te", code)
        self.assertNotIn("r_te", code)
        self.assertNotIn("--force-export", training_cell)
        self.assertIn('"--manifest", str(NATIVE_EXPORT_DIR)', training_cell)
        self.assertIn('"--deployment-target", "mt5-onnx"', training_cell)
        self.assertIn('"--seq-len", "60"', training_cell)
        self.assertIn('str(PROJECT_DIR / "train_model.py")', code)
        self.assertIn("subprocess.check_call(training_command", code)


if __name__ == "__main__":
    unittest.main()
