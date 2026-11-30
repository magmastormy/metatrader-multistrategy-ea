import ast
import json
import os
import shutil
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import numpy as np
import onnx
from onnx import TensorProto, helper
from sklearn.preprocessing import StandardScaler

from data_pipeline import save_scaler_to_bin


ROOT = Path(__file__).resolve().parents[1]


def write_candidate(directory: Path, feature_count: int = 70) -> dict:
    output = helper.make_tensor_value_info("output", TensorProto.FLOAT, [1, 3])
    graph = helper.make_graph(
        [helper.make_node(
            "Constant",
            [],
            ["output"],
            value=helper.make_tensor("value", TensorProto.FLOAT, [1, 3], [0.0, 1.0, 0.0]),
        )],
        "native70_test",
        [helper.make_tensor_value_info("input", TensorProto.FLOAT, [1, 60, feature_count])],
        [output],
    )
    model = helper.make_model(graph, opset_imports=[helper.make_opsetid("", 12)])
    onnx.checker.check_model(model)
    model_path = directory / "candidate.onnx"
    onnx.save(model, model_path)

    features = np.arange(20 * feature_count, dtype=np.float64).reshape(20, feature_count) + 1.0
    scaler = StandardScaler().fit(features)
    scaler_path = directory / "candidate-scaler.bin"
    save_scaler_to_bin(scaler, scaler_path)
    contract_path = directory / "candidate.contract.npz"
    np.savez_compressed(
        contract_path,
        sequence_length=np.array(60),
        feature_count=np.array(feature_count),
        class_labels=np.array([-1, 0, 1], dtype=np.int64),
        scaler_mean=scaler.mean_,
        scaler_scale=scaler.scale_,
        feature_profile=np.array("mt5-onnx"),
    )
    metadata_path = Path(str(model_path) + ".trainmeta.json")
    metadata_path.write_text(json.dumps({
        "model": model_path.name,
        "n_train": 20,
        "train_label_end": "2024-01-01T00:00:00",
        "seq_len": 60,
        "feature_count": feature_count,
        "feature_profile": "mt5-onnx",
        "deployment_gate_passed": True,
        "forced_export": False,
    }), encoding="utf-8")
    return {
        "model_path": model_path,
        "scaler_path": scaler_path,
        "contract_path": contract_path,
        "metadata_path": metadata_path,
    }


class NativeRuntimeContractTests(unittest.TestCase):
    def test_trainer_records_gate_provenance_for_deployment(self):
        tree = ast.parse((ROOT / "Python/train_model.py").read_text(encoding="utf-8"))
        helper = next(
            node for node in tree.body
            if isinstance(node, ast.FunctionDef) and node.name == "_publish_training_artifacts"
        )
        metadata_call = next(
            node for node in ast.walk(helper)
            if isinstance(node, ast.Call) and isinstance(node.func, ast.Name)
            and node.func.id == "save_train_meta"
        )
        keywords = {keyword.arg: ast.unparse(keyword.value) for keyword in metadata_call.keywords}
        self.assertEqual(keywords["deployment_gate_passed"], "deploy_ok")
        self.assertEqual(keywords["forced_export"], "force_export")

    def test_inference_scaler_is_bound_to_the_validated_file_bytes(self):
        scaler = (ROOT / "Core/AI/PipelineScaler.mqh").read_text(encoding="utf-8")
        contract = (ROOT / "Core/AI/NativeModelContract.mqh").read_text(encoding="utf-8")
        adapter = (ROOT / "Core/Strategy/OnnxAIStrategyAdapter.mqh").read_text(encoding="utf-8")
        pipeline = (ROOT / "Core/AI/FeaturePipelineONNX.mqh").read_text(encoding="utf-8")
        self.assertIn("ulong GetScalerHash() const", scaler)
        self.assertIn("ulong GetScalerHash() const", contract)
        self.assertIn("ulong GetScalerHash() const", pipeline)
        self.assertIn("m_boundScalerHash = contract.GetScalerHash();", adapter)
        self.assertEqual(adapter.count("m_featurePipeline.GetScalerHash() != m_boundScalerHash"), 2)
        self.assertIn("m_scalerHash = NativeFnv1a64(bytes);", scaler)
        self.assertIn("m_boundScalerHash = 0;", adapter)

    def test_deployment_resources_are_not_hidden_by_gitignore(self):
        import subprocess

        for relative in (
            "Resources/model.onnx",
            "Resources/scaler.bin",
            "Resources/model.contract.txt",
        ):
            result = subprocess.run(
                ["git", "check-ignore", "--no-index", relative],
                cwd=ROOT,
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(result.returncode, 0, relative)

    def test_runtime_requires_bound_contract_and_model_hash(self):
        adapter = (ROOT / "Core/Strategy/OnnxAIStrategyAdapter.mqh").read_text(encoding="utf-8")
        brain = (ROOT / "AIModules/OnnxBrain.mqh").read_text(encoding="utf-8")
        self.assertIn("CNativeModelContract contract;", adapter)
        self.assertIn("contract.Load(m_modelBuffer, m_brain.GetModelHash()", adapter)
        self.assertIn("NativeFnv1a64(modelBuffer)", brain)
        self.assertIn("ulong GetModelHash() const", brain)
        contract_path = ROOT / "Core/AI/NativeModelContract.mqh"
        self.assertTrue(contract_path.is_file(), "native runtime contract validator is missing")
        contract = contract_path.read_text(encoding="utf-8")
        self.assertIn("MT5_NATIVE70_CONTRACT_V1", contract)
        self.assertIn('ReadField(handle, "class_0", "-1")', contract)
        self.assertIn('ReadField(handle, "class_1", "0")', contract)
        self.assertIn('ReadField(handle, "class_2", "1")', contract)
        self.assertIn("fnv1a64", contract)


class NativeModelDeploymentTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        try:
            import package_native_model as module
        except ImportError as exc:
            raise AssertionError("canonical native model packager is missing") from exc
        cls.packager = module

    def test_valid_bundle_is_staged_with_runtime_contract(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            candidate = write_candidate(root)
            output = root / "resources"
            result = self.packager.package_native_model(**candidate, resource_dir=output)
            self.assertEqual(result["model.onnx"], output / "model.onnx")
            self.assertEqual(result["scaler.bin"], output / "scaler.bin")
            contract = (output / "model.contract.txt").read_text(encoding="ascii")
            self.assertTrue(contract.startswith("MT5_NATIVE70_CONTRACT_V1\n"))
            self.assertIn("sequence_length=60\n", contract)
            self.assertIn("feature_count=70\n", contract)
            self.assertIn("class_0=-1\nclass_1=0\nclass_2=1\n", contract)
            self.assertIn(
                f"model_hash={self.packager.fnv1a64(candidate['model_path'].read_bytes()):016X}\n",
                contract,
            )
            self.assertIn(
                f"scaler_hash={self.packager.fnv1a64(candidate['scaler_path'].read_bytes()):016X}\n",
                contract,
            )
            self.assertTrue((output / "model.onnx.contract.npz").is_file())
            self.assertTrue((output / "model.onnx.trainmeta.json").is_file())

    def test_non_singleton_batch_dimensions_are_rejected(self):
        for tensor_index in (0, 1):
            with self.subTest(tensor_index=tensor_index), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                candidate = write_candidate(root)
                model = onnx.load(candidate["model_path"])
                value_info = (
                    model.graph.input[0] if tensor_index == 0 else model.graph.output[0]
                )
                value_info.type.tensor_type.shape.dim[0].dim_value = 2
                onnx.save(model, candidate["model_path"])
                with self.assertRaises(ValueError):
                    self.packager.package_native_model(
                        **candidate, resource_dir=root / "resources"
                    )
                self.assertFalse((root / "resources").exists())

    def test_incompatible_legacy_shape_is_rejected_before_promotion(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            candidate = write_candidate(root, feature_count=57)
            output = root / "resources"
            with self.assertRaisesRegex(ValueError, "60x70"):
                self.packager.package_native_model(**candidate, resource_dir=output)
            self.assertFalse(output.exists())

    def test_scaler_contract_mismatch_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            candidate = write_candidate(root)
            contract = dict(np.load(candidate["contract_path"]))
            contract["scaler_mean"] = contract["scaler_mean"] + 1.0
            np.savez_compressed(candidate["contract_path"], **contract)
            with self.assertRaisesRegex(ValueError, "scaler"):
                self.packager.package_native_model(
                    **candidate, resource_dir=root / "resources"
                )

    def test_forced_or_ungated_training_artifact_is_rejected(self):
        for gate, forced in ((False, False), (True, True)):
            with self.subTest(gate=gate, forced=forced), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                candidate = write_candidate(root)
                metadata = json.loads(candidate["metadata_path"].read_text(encoding="utf-8"))
                metadata["deployment_gate_passed"] = gate
                metadata["forced_export"] = forced
                candidate["metadata_path"].write_text(json.dumps(metadata), encoding="utf-8")
                with self.assertRaisesRegex(ValueError, "deployment gate"):
                    self.packager.package_native_model(
                        **candidate, resource_dir=root / "resources"
                    )

    def test_existing_resources_require_explicit_replacement(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            candidate = write_candidate(root)
            output = root / "resources"
            output.mkdir()
            existing = output / "model.onnx"
            existing.write_bytes(b"preserve-me")
            with self.assertRaisesRegex(FileExistsError, "replace"):
                self.packager.package_native_model(**candidate, resource_dir=output)
            self.assertEqual(existing.read_bytes(), b"preserve-me")

    def test_staging_stays_on_destination_volume(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            candidate = write_candidate(root)
            output = root / "resources"
            stage_directories = []
            real_mkdtemp = tempfile.mkdtemp

            def record_stage(*args, **kwargs):
                stage_directories.append(kwargs.get("dir"))
                return real_mkdtemp(*args, **kwargs)

            with patch.object(self.packager.tempfile, "mkdtemp", side_effect=record_stage):
                self.packager.package_native_model(**candidate, resource_dir=output)
            self.assertTrue(stage_directories)
            self.assertTrue(all(Path(path) == output for path in stage_directories))

    def test_promoted_bytes_are_the_validated_snapshot(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            candidate = write_candidate(root)
            validated = {name: candidate[name].read_bytes() for name in candidate}
            validate_model = self.packager._validate_model

            def mutate_after_validation(path, payload=None):
                validate_model(path, payload=payload)
                candidate["model_path"].write_bytes(b"changed-after-validation")
                candidate["scaler_path"].write_bytes(b"changed-after-validation")
                candidate["contract_path"].write_bytes(b"changed-after-validation")
                candidate["metadata_path"].write_bytes(b"changed-after-validation")

            output = root / "resources"
            with patch.object(self.packager, "_validate_model", side_effect=mutate_after_validation):
                self.packager.package_native_model(**candidate, resource_dir=output)
            self.assertEqual((output / "model.onnx").read_bytes(), validated["model_path"])
            self.assertEqual((output / "scaler.bin").read_bytes(), validated["scaler_path"])
            self.assertEqual(
                (output / "model.onnx.contract.npz").read_bytes(), validated["contract_path"]
            )
            self.assertEqual(
                (output / "model.onnx.trainmeta.json").read_bytes(), validated["metadata_path"]
            )

    def test_failed_rollback_preserves_last_known_good_backup(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            output = root / "resources"
            self.packager.package_native_model(**write_candidate(root), resource_dir=output)
            old_model = (output / "model.onnx").read_bytes()
            replacement_root = root / "replacement"
            replacement_root.mkdir()
            replacement = write_candidate(replacement_root)
            replacement_model = onnx.load(replacement["model_path"])
            replacement_model.graph.name = "replacement_native70_test"
            onnx.save(replacement_model, replacement["model_path"])
            real_replace = os.replace

            def fail_install_and_rollback(source, destination):
                source = Path(source)
                destination = Path(destination)
                if source.name == "scaler.bin" and ".native-model-stage-" in source.parent.name:
                    raise OSError("injected install failure")
                if (
                    source.name == "model.onnx"
                    and ".native-model-backup-" in source.parent.name
                    and destination == output / "model.onnx"
                ):
                    raise OSError("injected rollback failure")
                return real_replace(source, destination)

            with patch.object(self.packager.os, "replace", side_effect=fail_install_and_rollback):
                with self.assertRaisesRegex(RuntimeError, "backup preserved"):
                    self.packager.package_native_model(
                        **replacement, resource_dir=output, replace=True
                    )
            backups = list(output.glob(".native-model-backup-*"))
            self.assertEqual(len(backups), 1)
            self.assertEqual((backups[0] / "model.onnx").read_bytes(), old_model)

    def test_trainer_publishes_complete_artifact_set_after_gate(self):
        source = (ROOT / "Python/train_model.py").read_text(encoding="utf-8")
        tree = ast.parse(source)
        main = next(node for node in tree.body if isinstance(node, ast.FunctionDef) and node.name == "main")
        scale_call = next(
            node for node in ast.walk(main)
            if isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and node.func.id == "_scale_splits"
        )
        self.assertEqual(len(scale_call.args), 3)
        self.assertFalse(scale_call.keywords)
        gate = next(
            node for node in main.body
            if isinstance(node, ast.Assign)
            and any(isinstance(target, ast.Name) and target.id == "deploy_ok" for target in node.targets)
        )
        publication = next(
            node for node in ast.walk(main)
            if isinstance(node, ast.Call) and isinstance(node.func, ast.Name)
            and node.func.id == "_publish_training_artifacts"
        )
        self.assertLess(gate.lineno, publication.lineno)
        self.assertNotIn("save_scaler_to_bin", ast.unparse(main))

    def test_trainer_artifact_rollback_preserves_previous_bundle(self):
        source = (ROOT / "Python/train_model.py").read_text(encoding="utf-8")
        tree = ast.parse(source)
        helper = next(
            node for node in tree.body
            if isinstance(node, ast.FunctionDef) and node.name == "_publish_training_artifacts"
        )
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            output = root / "candidate.onnx"
            scaler_output = root / "scaler.bin"
            previous = {
                output: b"old-model",
                output.with_suffix(".contract.npz"): b"old-contract",
                Path(str(output) + ".trainmeta.json"): b"old-metadata",
                scaler_output: b"old-scaler",
            }
            for path, payload in previous.items():
                path.write_bytes(payload)
            staged_model = root / "candidate.tmp.onnx"
            staged_model.write_bytes(b"new-model")
            scaler = type("Scaler", (), {
                "mean_": np.zeros(70), "scale_": np.ones(70),
            })()
            namespace = {
                "Path": Path, "np": np, "tempfile": tempfile, "os": os,
                "shutil": shutil,
                "save_scaler_to_bin": lambda model, path: Path(path).write_bytes(b"new-scaler"),
                "save_train_meta": lambda model, *args, **kwargs: Path(
                    str(model) + ".trainmeta.json"
                ).write_bytes(b"new-metadata"),
            }
            exec(compile(ast.Module(body=[helper], type_ignores=[]), "train_model.py", "exec"), namespace)
            real_replace = os.replace

            def fail_contract_install(source, destination):
                if Path(source).name == "candidate.contract.npz" and ".training-stage-" in Path(source).parent.name:
                    raise OSError("injected contract failure")
                return real_replace(source, destination)

            with patch.object(os, "replace", side_effect=fail_contract_install):
                with self.assertRaisesRegex(OSError, "injected contract failure"):
                    namespace["_publish_training_artifacts"](
                        output=output, scaler_output=scaler_output, temp_output=staged_model,
                        scaler=scaler, raw_train_split=(
                            np.zeros((1, 60, 70)), np.zeros(1), np.ones(1), np.zeros(1),
                            np.array(["2024-01-01"], dtype="datetime64[D]"),
                            np.array(["2024-01-02"], dtype="datetime64[D]"),
                        ),
                        raw_val_split=(None, None, None, None, np.array([], dtype="datetime64[D]"), None),
                        metadata=type("Metadata", (), {
                            "seq_len": 60, "n_features": 70, "deployment_target": "mt5-onnx",
                        })(),
                        deploy_ok=True, force_export=False,
                    )
            for path, payload in previous.items():
                self.assertEqual(path.read_bytes(), payload)


if __name__ == "__main__":
    unittest.main()
