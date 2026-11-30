import argparse
import json
from pathlib import Path
from textwrap import dedent


def markdown(source: str) -> dict:
    return {
        "cell_type": "markdown",
        "metadata": {},
        "source": dedent(source).strip().splitlines(keepends=True),
    }


def code(source: str) -> dict:
    return {
        "cell_type": "code",
        "execution_count": None,
        "metadata": {},
        "outputs": [],
        "source": dedent(source).strip().splitlines(keepends=True),
    }


notebook = {
    "cells": [
        markdown(
            """
            # MT5 Native70 canonical training — Google Colab

            This notebook is a thin platform wrapper around `Python/train_model.py`.
            It does not implement features, labels, splits, scaling, architectures,
            CPCV, or stacking. The canonical trainer owns those contracts and all
            deployment gates.

            Runtime contract: `float32 [1, 60, 70] -> [1, 3]`, with classes
            `0=SELL, 1=NEUTRAL, 2=BUY`. Export gate failure is fatal; no force export
            or automatic deployment is used.

            Before running:
            1. Select a GPU runtime (or explicitly set `DEVICE=cpu`).
            2. Place the **current repository's `Python` folder** at
               `/content/project`, or set `PROJECT_DIR` to that folder. This notebook
               never clones a repository.
            3. Upload the complete MT5 native export directory, including
               `manifest.json`, chunk CSVs, and `.done.json` files, to Drive at
               `MyDrive/ColabData/AITraining_Native70`, or set `NATIVE_EXPORT_DIR`.
            4. Run cells in order. Training is not performed by generation or tests.
            """
        ),
        markdown("## 1. Mount Drive and select local source/data/output paths"),
        code(
            """
            import os
            import subprocess
            import sys
            from pathlib import Path

            # Explicit local source selection: upload the current Python folder.
            PROJECT_DIR = Path(os.environ.get("PROJECT_DIR", "/content/project")).expanduser().resolve()
            required_sources = (
                "train_model.py", "data_pipeline.py", "models.py",
                "validate_model.py", "train_common.py", "safe_pickle.py", "requirements.txt",
            )
            missing_sources = [name for name in required_sources if not (PROJECT_DIR / name).is_file()]
            if missing_sources:
                raise FileNotFoundError(
                    f"Upload the current repository Python folder to {PROJECT_DIR} "
                    f"or set PROJECT_DIR. Missing: {missing_sources}"
                )
            sys.path.insert(0, str(PROJECT_DIR))

            from google.colab import drive
            drive.mount("/content/drive", force_remount=False)
            DRIVE_ROOT = Path("/content/drive/MyDrive")

            NATIVE_EXPORT_DIR = Path(
                os.environ.get("NATIVE_EXPORT_DIR", str(DRIVE_ROOT / "ColabData" / "AITraining_Native70"))
            ).expanduser().resolve()
            if NATIVE_EXPORT_DIR.is_file() and NATIVE_EXPORT_DIR.name == "manifest.json":
                NATIVE_EXPORT_DIR = NATIVE_EXPORT_DIR.parent
            if not NATIVE_EXPORT_DIR.is_dir():
                raise FileNotFoundError(
                    f"Upload the native export directory to {NATIVE_EXPORT_DIR} "
                    "or set NATIVE_EXPORT_DIR."
                )

            MODEL_DIR = Path(os.environ.get("MODEL_DIR", str(DRIVE_ROOT / "ColabModels"))).expanduser().resolve()
            MODEL_OUTPUT = MODEL_DIR / "mt5_native70.onnx"
            SCALER_OUTPUT = MODEL_DIR / "scaler.bin"
            DEVICE = os.environ.get("DEVICE", "cuda")

            import torch
            if DEVICE == "cuda" and not torch.cuda.is_available():
                raise RuntimeError("CUDA was requested but is unavailable; select a GPU runtime or set DEVICE=cpu.")

            print(f"Project source : {PROJECT_DIR}")
            print(f"Native export  : {NATIVE_EXPORT_DIR}")
            print(f"Model output   : {MODEL_OUTPUT}")
            print(f"Scaler output  : {SCALER_OUTPUT}")
            print(f"Device         : {DEVICE}")
            """
        ),
        markdown("## 2. Install the repository's canonical dependencies"),
        code(
            """
            subprocess.check_call([
                sys.executable, "-m", "pip", "install", "-q",
                "-r", str(PROJECT_DIR / "requirements.txt"),
            ])
            print("Canonical requirements installed.")
            """
        ),
        markdown(
            """
            ## 3. Verify the uploaded native manifest

            Prefer the repository's canonical `verify_native_export`. If that helper
            is unavailable, fail-closed JSON/header checks provide a limited preflight;
            they do not replace canonical ingestion during training. Partial exports
            are reported, not silently expanded with other symbols or data.
            """
        ),
        code(
            """
            import csv
            import json

            def simple_native_manifest_preflight(directory: Path) -> dict:
                root = Path(directory)
                manifest_path = root / "manifest.json"
                manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
                if manifest.get("schema_version") != 1 or manifest.get("feature_profile") != "mt5-native70":
                    raise ValueError("Unsupported native export manifest schema")
                if manifest.get("sequence_length") != 60 or manifest.get("feature_count") != 70:
                    raise ValueError("Native export must declare sequence length 60 and feature count 70")
                if manifest.get("status") not in {"complete", "partial"}:
                    raise ValueError("Invalid native export status")
                if not isinstance(manifest.get("symbols_incomplete"), list):
                    raise ValueError("Native manifest must declare symbols_incomplete")
                requested = manifest.get("symbols_requested")
                if not isinstance(requested, list) or len(requested) != 13 or len(set(requested)) != 13:
                    raise ValueError("Native manifest must request the configured 13 unique symbols")
                declared_cap = manifest.get("max_dataset_bytes")
                if not isinstance(declared_cap, int) or isinstance(declared_cap, bool) or not 0 < declared_cap <= 40_000_000_000:
                    raise ValueError("Native manifest exceeds the hard 40,000,000,000-byte cap")
                aggregate_bytes = sum(path.stat().st_size for path in root.rglob("*") if path.is_file())
                if aggregate_bytes > declared_cap:
                    raise ValueError("Native export exceeds its declared byte cap")
                expected_header = [
                    "symbol", "timeframe", "date", "open", "high", "low", "close", "volume", "spread",
                    *[f"feature_{index:02d}" for index in range(70)], "family_id", "asset_class",
                ]
                csv_paths = sorted(root.rglob("*.csv"))
                if not csv_paths:
                    raise ValueError("Native export contains no chunk CSVs")
                for csv_path in csv_paths:
                    with csv_path.open("r", encoding="utf-8", newline="") as handle:
                        header = next(csv.reader(handle), [])
                    if header != expected_header:
                        raise ValueError(f"Native 81-column schema mismatch for {csv_path.name}")
                return {
                    "verification": "simple JSON/header preflight; canonical trainer must verify ingestion",
                    "status": manifest["status"],
                    "aggregate_bytes": aggregate_bytes,
                    "max_dataset_bytes": declared_cap,
                    "chunks": len(csv_paths),
                    "symbols_requested": requested,
                    "symbols_missing": manifest.get("symbols_missing", []),
                    "symbols_without_rows": manifest.get("symbols_without_rows", []),
                    "symbols_incomplete": manifest.get("symbols_incomplete", []),
                }

            try:
                from data_pipeline import verify_native_export
            except ImportError:
                manifest_report = simple_native_manifest_preflight(NATIVE_EXPORT_DIR)
            else:
                manifest_report = verify_native_export(NATIVE_EXPORT_DIR)
                manifest_report = {"verification": "canonical verify_native_export", **manifest_report}
            print(json.dumps(manifest_report, indent=2))
            """
        ),
        markdown(
            """
            ## 4. Invoke the canonical trainer

            All validation and export gates remain at their canonical defaults.
            `--force-export` is deliberately absent.
            """
        ),
        code(
            """
            import shlex

            training_command = [
                sys.executable, str(PROJECT_DIR / "train_model.py"),
                "--manifest", str(NATIVE_EXPORT_DIR),
                "--deployment-target", "mt5-onnx",
                "--seq-len", "60",
                "--model", "ensemble",
                "--epochs", "60",
                "--batch-size", "64",
                "--device", DEVICE,
                "--output", str(MODEL_OUTPUT),
                "--scaler-output", str(SCALER_OUTPUT),
            ]
            print("Canonical trainer invocation:")
            print(shlex.join(training_command))
            subprocess.check_call(training_command, cwd=str(PROJECT_DIR))
            """
        ),
        markdown(
            """
            ## 5. Deployment handoff (manual only)

            A successful subprocess means the canonical trainer completed and its
            gates permitted artifact creation. This notebook performs no post-training
            validation, file promotion, copying, rename, or MT5 deployment.
            """
        ),
        code(
            r"""
            contract_output = MODEL_OUTPUT.with_suffix(".contract.npz")
            metadata_output = Path(str(MODEL_OUTPUT) + ".trainmeta.json")
            print("DEPLOYMENT HANDOFF — MANUAL REVIEW REQUIRED")
            print(f"ONNX candidate : {MODEL_OUTPUT}")
            print(f"Scaler         : {SCALER_OUTPUT}")
            print(f"Contract record: {contract_output}")
            print(f"Training record: {metadata_output}")
            print("Nothing was verified, promoted, copied, renamed, or deployed by this notebook.")
            print("Required runtime contract: float32 [1,60,70] -> [1,3]; scaler width 70.")
            print("Manual validation and deployment: run Python/package_native_model.py with")
            print("--model <candidate.onnx> --scaler <scaler.bin> --contract <candidate.contract.npz>")
            print("--metadata <candidate.onnx.trainmeta.json> --resource-dir Resources --replace.")
            print("The packager writes Resources/model.onnx, Resources/scaler.bin, and the bound contract records.")
            print("EA binding: #resource \"Resources\\\\model.onnx\" as uchar model_resource[]; OnInit runs ArrayCopy(g_onnxModel, model_resource) before ValidateInputs().")
            print("Recompile the EA after the packager updates its Resources; there is no notebook hot-swap or automatic promotion path.")
            """
        ),
    ],
    "metadata": {
        "kernelspec": {
            "display_name": "Python 3",
            "language": "python",
            "name": "python3",
        },
        "language_info": {
            "name": "python",
            "version": "3.10.0",
        },
    },
    "nbformat": 4,
    "nbformat_minor": 4,
}


def main() -> None:
    parser = argparse.ArgumentParser(description="Generate the canonical MT5 Native70 Colab wrapper notebook.")
    parser.add_argument(
        "--output",
        type=Path,
        default=Path(__file__).with_name("train_all_models_colab.ipynb"),
        help="Destination notebook path (defaults beside this script).",
    )
    output_path = parser.parse_args().output
    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(json.dumps(notebook, indent=1) + "\n", encoding="utf-8")
    print(f"Done: {output_path}")


if __name__ == "__main__":
    main()
