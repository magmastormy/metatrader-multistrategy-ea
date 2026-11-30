from __future__ import annotations

import argparse
import io
import json
import os
import shutil
import struct
import tempfile
from pathlib import Path

import numpy as np
import onnx
from onnx import TensorProto


NATIVE_SEQUENCE_LENGTH = 60
NATIVE_FEATURE_COUNT = 70
NATIVE_CLASS_COUNT = 3
NATIVE_FEATURE_PROFILE = "mt5-onnx"
CONTRACT_MAGIC = "MT5_NATIVE70_CONTRACT_V1"
TARGET_NAMES = (
    "model.onnx",
    "scaler.bin",
    "model.contract.txt",
    "model.onnx.contract.npz",
    "model.onnx.trainmeta.json",
)


def fnv1a64(payload: bytes) -> int:
    value = 0xCBF29CE484222325
    for byte in payload:
        value ^= byte
        value = (value * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    return value


def _scalar(contract: dict, name: str) -> int:
    value = np.asarray(contract[name])
    if value.shape != ():
        raise ValueError(f"contract field {name} must be scalar")
    return int(value.item())


def _validate_metadata(path: Path, model_path: Path, feature_count: int, payload: bytes | None = None) -> dict:
    metadata = json.loads((payload if payload is not None else path.read_bytes()).decode("utf-8"))
    if metadata.get("model") != model_path.name:
        raise ValueError("training metadata model does not match the candidate")
    if metadata.get("deployment_gate_passed") is not True:
        raise ValueError("candidate did not pass its deployment gate")
    if metadata.get("forced_export") is not False:
        raise ValueError("forced-export candidates did not pass the deployment gate")
    if metadata.get("seq_len") != NATIVE_SEQUENCE_LENGTH:
        raise ValueError("training metadata sequence length must be 60")
    if metadata.get("feature_count") != feature_count:
        raise ValueError("training metadata feature count does not match")
    if metadata.get("feature_profile") != NATIVE_FEATURE_PROFILE:
        raise ValueError("training metadata feature profile must be mt5-onnx")
    if not metadata.get("train_label_end"):
        raise ValueError("training metadata is missing label-end provenance")
    return metadata


def _validate_model(model_path: Path, payload: bytes | None = None) -> None:
    model = onnx.load_model_from_string(payload if payload is not None else model_path.read_bytes())
    onnx.checker.check_model(model)
    if len(model.graph.input) != 1 or len(model.graph.output) != 1:
        raise ValueError("native model must have exactly one input and one output")
    input_info = model.graph.input[0]
    output_info = model.graph.output[0]
    input_shape = [dim.dim_param or dim.dim_value for dim in input_info.type.tensor_type.shape.dim]
    output_shape = [dim.dim_param or dim.dim_value for dim in output_info.type.tensor_type.shape.dim]
    if input_shape != [1, NATIVE_SEQUENCE_LENGTH, NATIVE_FEATURE_COUNT]:
        raise ValueError(
            f"native model requires exact 60x{NATIVE_FEATURE_COUNT} input with batch 1, got {input_shape}"
        )
    if output_shape != [1, NATIVE_CLASS_COUNT]:
        raise ValueError(
            f"native model requires exact {NATIVE_CLASS_COUNT} outputs with batch 1, got {output_shape}"
        )
    if input_info.type.tensor_type.elem_type != TensorProto.FLOAT:
        raise ValueError("native model input must be float32")
    if output_info.type.tensor_type.elem_type != TensorProto.FLOAT:
        raise ValueError("native model output must be float32")

    import onnxruntime as ort

    session = ort.InferenceSession(model.SerializeToString(), providers=["CPUExecutionProvider"])
    outputs = session.run(None, {
        session.get_inputs()[0].name: np.zeros((1, NATIVE_SEQUENCE_LENGTH, NATIVE_FEATURE_COUNT), dtype=np.float32)
    })
    if len(outputs) != 1 or outputs[0].shape != (1, NATIVE_CLASS_COUNT):
        raise ValueError("native model runtime output shape is invalid")
    if not np.isfinite(outputs[0]).all():
        raise ValueError("native model produced non-finite logits")


def _validate_contract(
    contract_path: Path,
    scaler_path: Path,
    feature_count: int,
    contract_payload: bytes | None = None,
    scaler_payload: bytes | None = None,
) -> None:
    with np.load(
        io.BytesIO(contract_payload if contract_payload is not None else contract_path.read_bytes()),
        allow_pickle=False,
    ) as contract:
        if _scalar(contract, "sequence_length") != NATIVE_SEQUENCE_LENGTH:
            raise ValueError("artifact contract sequence length must be 60")
        if _scalar(contract, "feature_count") != NATIVE_FEATURE_COUNT:
            raise ValueError("artifact contract feature count must be 70")
        if str(contract["feature_profile"].item()) != NATIVE_FEATURE_PROFILE:
            raise ValueError("artifact contract feature profile must be mt5-onnx")
        labels = np.asarray(contract["class_labels"], dtype=np.int64)
        if labels.shape != (NATIVE_CLASS_COUNT,) or not np.array_equal(labels, [-1, 0, 1]):
            raise ValueError("artifact contract class labels must be [-1, 0, 1]")
        mean = np.asarray(contract["scaler_mean"], dtype=np.float64)
        scale = np.asarray(contract["scaler_scale"], dtype=np.float64)
        if mean.shape != (feature_count,) or scale.shape != (feature_count,):
            raise ValueError("artifact contract scaler dimensions do not match")
        if not np.isfinite(mean).all() or not np.isfinite(scale).all() or (scale <= 0).any():
            raise ValueError("artifact contract scaler values are invalid")

    payload = scaler_payload if scaler_payload is not None else scaler_path.read_bytes()
    if len(payload) != 4 + feature_count * 16:
        raise ValueError("scaler binary size does not match the native contract")
    binary_count = struct.unpack_from("<i", payload)[0]
    if binary_count != feature_count:
        raise ValueError("scaler binary feature count does not match")
    binary_mean = np.frombuffer(payload, dtype="<f8", count=feature_count, offset=4)
    binary_scale = np.frombuffer(payload, dtype="<f8", count=feature_count, offset=4 + feature_count * 8)
    if not np.array_equal(binary_mean, mean) or not np.array_equal(binary_scale, scale):
        raise ValueError("scaler binary does not exactly match the artifact contract")


def _promote(staged: Path, resource_dir: Path, replace: bool) -> None:
    resource_dir.mkdir(parents=True, exist_ok=True)
    targets = [resource_dir / name for name in TARGET_NAMES]
    if not replace and any(path.exists() for path in targets):
        raise FileExistsError("resources already exist; use --replace for an explicit deployment")
    backup = Path(tempfile.mkdtemp(prefix=".native-model-backup-", dir=resource_dir))
    moved_old = []
    installed_new = []
    rollback_failed = False
    try:
        for name, target in zip(TARGET_NAMES, targets):
            if target.exists():
                if not replace:
                    raise FileExistsError(f"deployment target exists: {target}")
                old = backup / name
                os.replace(target, old)
                moved_old.append((old, target))
            os.replace(staged / name, target)
            installed_new.append(target)
    except Exception as original:
        rollback_errors = []
        restored = {target for _, target in moved_old}
        for target in reversed(installed_new):
            if target in restored:
                continue
            try:
                target.unlink(missing_ok=True)
            except OSError as exc:
                rollback_errors.append(str(exc))
        for old, target in reversed(moved_old):
            try:
                os.replace(old, target)
            except OSError as exc:
                rollback_errors.append(str(exc))
        if rollback_errors:
            rollback_failed = True
            raise RuntimeError(
                f"deployment rollback failed; backup preserved at {backup}: {rollback_errors}"
            ) from original
        raise
    finally:
        if not rollback_failed:
            shutil.rmtree(backup, ignore_errors=True)


def package_native_model(
    model_path: str | Path,
    scaler_path: str | Path,
    contract_path: str | Path,
    metadata_path: str | Path,
    resource_dir: str | Path,
    replace: bool = False,
) -> dict:
    model_path = Path(model_path)
    scaler_path = Path(scaler_path)
    contract_path = Path(contract_path)
    metadata_path = Path(metadata_path)
    resource_dir = Path(resource_dir)
    for path in (model_path, scaler_path, contract_path, metadata_path):
        if not path.is_file():
            raise FileNotFoundError(path)

    model_payload = model_path.read_bytes()
    scaler_payload = scaler_path.read_bytes()
    contract_payload = contract_path.read_bytes()
    metadata_payload = metadata_path.read_bytes()
    _validate_model(model_path, payload=model_payload)
    _validate_metadata(metadata_path, model_path, NATIVE_FEATURE_COUNT, payload=metadata_payload)
    _validate_contract(
        contract_path, scaler_path, NATIVE_FEATURE_COUNT,
        contract_payload=contract_payload, scaler_payload=scaler_payload,
    )
    contract_text = (
        f"{CONTRACT_MAGIC}\n"
        "sequence_length=60\n"
        "feature_count=70\n"
        "class_count=3\n"
        "class_0=-1\n"
        "class_1=0\n"
        "class_2=1\n"
        "feature_profile=mt5-native70\n"
        "hash_algorithm=fnv1a64\n"
        f"model_bytes={len(model_payload)}\n"
        f"model_hash={fnv1a64(model_payload):016X}\n"
        f"scaler_bytes={len(scaler_payload)}\n"
        f"scaler_hash={fnv1a64(scaler_payload):016X}\n"
    )

    resource_dir.mkdir(parents=True, exist_ok=True)
    staged = Path(tempfile.mkdtemp(prefix=".native-model-stage-", dir=resource_dir))
    try:
        (staged / "model.onnx").write_bytes(model_payload)
        (staged / "scaler.bin").write_bytes(scaler_payload)
        (staged / "model.contract.txt").write_text(contract_text, encoding="ascii", newline="\n")
        (staged / "model.onnx.contract.npz").write_bytes(contract_payload)
        (staged / "model.onnx.trainmeta.json").write_bytes(metadata_payload)
        _promote(staged, resource_dir, replace)
    finally:
        shutil.rmtree(staged, ignore_errors=True)
    return {name: resource_dir / name for name in TARGET_NAMES}


def main() -> None:
    parser = argparse.ArgumentParser(description="Validate and package a gated native70 ONNX model bundle.")
    parser.add_argument("--model", required=True)
    parser.add_argument("--scaler", required=True)
    parser.add_argument("--contract", required=True)
    parser.add_argument("--metadata", required=True)
    parser.add_argument("--resource-dir", default="Resources")
    parser.add_argument("--replace", action="store_true")
    args = parser.parse_args()
    result = package_native_model(
        model_path=args.model,
        scaler_path=args.scaler,
        contract_path=args.contract,
        metadata_path=args.metadata,
        resource_dir=args.resource_dir,
        replace=args.replace,
    )
    for name, path in result.items():
        print(f"{name}={path}")


if __name__ == "__main__":
    main()
