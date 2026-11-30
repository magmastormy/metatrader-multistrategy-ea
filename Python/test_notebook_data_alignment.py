"""Data-contract regression checks delegated by notebooks to the canonical pipeline."""

import ast
import json
import unittest
from pathlib import Path

import numpy as np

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


class NotebookCanonicalDelegationTests(unittest.TestCase):
    def test_notebooks_do_not_shadow_canonical_data_or_validation_helpers(self):
        canonical_names = {
            "build_dataset_splits", "_scale_splits", "fit_fold_feature_scaler",
            "transform_fold_features", "purged_time_split_indices", "run_cpcv",
            "triple_barrier_labels_with_ends", "prepare_sequences",
        }
        for name in NOTEBOOK_NAMES:
            notebook = json.loads((PYTHON_DIR / name).read_text(encoding="utf-8"))
            definitions = set()
            for cell in notebook["cells"]:
                if cell["cell_type"] != "code":
                    continue
                source = "\n".join(
                    line for line in "".join(cell.get("source", [])).splitlines()
                    if not line.lstrip().startswith(("!", "%"))
                )
                tree = ast.parse(source)
                definitions.update(
                    node.name for node in ast.walk(tree)
                    if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef))
                )
            with self.subTest(notebook=name):
                self.assertFalse(definitions & canonical_names)

    def test_every_wrapper_uses_native_manifest_ingestion_and_preflight(self):
        for name in NOTEBOOK_NAMES:
            notebook = json.loads((PYTHON_DIR / name).read_text(encoding="utf-8"))
            code = "\n".join(
                "".join(cell.get("source", []))
                for cell in notebook["cells"] if cell["cell_type"] == "code"
            )
            with self.subTest(notebook=name):
                self.assertIn('"--manifest"', code)
                self.assertIn('"--deployment-target", "mt5-onnx"', code)
                self.assertIn("verify_native_export", code)
                self.assertNotIn("pd.read_csv(", code)
                self.assertNotIn("build_dataset_splits(", code)


class CanonicalDataAlignmentTests(unittest.TestCase):
    def test_nested_split_purges_actual_label_end_across_boundaries(self):
        timestamps = np.array([40, 0, 70, 20, 60, 10, 50, 30], dtype="datetime64[s]")
        label_ends = timestamps.copy()
        label_ends[6] = np.datetime64("1970-01-01T00:01:00")
        fit_idx, val_idx = purged_time_split_indices(
            np.arange(len(timestamps)), timestamps, label_ends, validation_ratio=0.25
        )
        self.assertTrue(np.all(label_ends[fit_idx] < min(timestamps[val_idx])))

    def test_fold_scaler_uses_fit_timestamps_and_feature_axis_only(self):
        features = np.array(
            [
                [[0.0, 10.0], [2.0, 14.0], [4.0, 18.0]],
                [[6.0, 22.0], [8.0, 26.0], [10.0, 30.0]],
                [[1000.0, 100.0], [2000.0, 200.0], [3000.0, 300.0]],
            ],
            dtype=np.float32,
        )
        scaler = fit_fold_feature_scaler(features, np.array([0, 1]))
        transformed = transform_fold_features(features[[2]], scaler)
        self.assertEqual(scaler.n_features_in_, 2)
        np.testing.assert_allclose(scaler.mean_, features[:2].mean(axis=(0, 1)))
        np.testing.assert_allclose(scaler.scale_, features[:2].std(axis=(0, 1)))
        np.testing.assert_allclose(
            transformed,
            (features[[2]] - features[:2].mean(axis=(0, 1))) / features[:2].std(axis=(0, 1)),
            rtol=1e-5,
            atol=1e-5,
        )

    def test_final_scaler_matches_deployment_feature_axis(self):
        features = np.arange(24, dtype=np.float32).reshape(4, 3, 2)
        split = (
            features,
            np.array([0, 1, 2, 1]),
            np.ones(4),
            np.zeros(4),
            np.arange(4),
            np.arange(4),
        )
        train, _, _, scaler = _scale_splits(split, split, split)
        self.assertEqual(scaler.n_features_in_, 2)
        expected = (features - features.mean(axis=(0, 1))) / features.std(axis=(0, 1))
        np.testing.assert_allclose(train[0], expected, rtol=1e-5, atol=1e-5)


if __name__ == "__main__":
    unittest.main()
