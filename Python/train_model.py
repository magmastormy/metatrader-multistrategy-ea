from __future__ import annotations

import argparse
import copy
import inspect
import json
import os
import shutil
import sys
import tempfile
import types
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import numpy as np
import pandas as pd
import torch
import torch.nn as nn
from scipy.stats import spearmanr

from data_pipeline import (
    PipelineMetadata,
    _scale_splits,
    build_dataset_splits,
    iter_native_symbol_frames,
    save_scaler_to_bin,
)
from train_common import save_train_meta

PYTHON_BASE_FEATURE_COUNT = 57
PYTHON_BASE_SEQUENCE_LENGTH = 60
AI_ONNX_SEQ_LEN = 60
AI_FEATURE_VECTOR_SIZE = 70
from models import PatchTST, SequenceMLP, iTransformer
from validate_model import (
    cpcv_folds,
    fit_fold_feature_scaler,
    purged_time_split_indices,
    run_cpcv,
    transform_fold_features,
)


def compute_ic(model: nn.Module, loader, device: str) -> float:
    model.eval()
    scores, returns = [], []
    with torch.no_grad():
        for x, _y, _w, ret in loader:
            probs = torch.softmax(model(x.to(device)), dim=-1).cpu().numpy()
            scores.extend((probs[:, 2] - probs[:, 0]).tolist())
            returns.extend(ret.numpy().tolist())
    ic, _ = spearmanr(scores, returns)
    return float(ic) if not np.isnan(ic) else 0.0


def train_epoch(
    model: nn.Module,
    loader,
    optimizer,
    scheduler,
    criterion,
    device: str,
) -> float:
    model.train()
    xla = _is_xla(device)
    # Accumulate on-device: a per-batch .item() forces a host sync every step
    # (and a graph cut on XLA/TPU).
    total_loss = None
    for x, y, w, _ret in loader:
        x = x.to(device)
        y = y.to(device)
        w = w.to(device)
        optimizer.zero_grad()
        loss = (criterion(model(x), y) * w).mean()
        loss.backward()
        torch.nn.utils.clip_grad_norm_(model.parameters(), 1.0)
        optimizer.step()
        scheduler.step()
        if xla:
            _xla_sync()
        total_loss = loss.detach() if total_loss is None else total_loss + loss.detach()
    if total_loss is None:
        return 0.0
    return float(total_loss.item()) / max(1, len(loader))


def _is_xla(device) -> bool:
    return str(device).lower().startswith(("xla", "tpu"))


def _xla_sync() -> None:
    import torch_xla

    if hasattr(torch_xla, "sync"):
        torch_xla.sync()
    else:  # older torch_xla releases
        import torch_xla.core.xla_model as xm

        xm.mark_step()


def resolve_device(device: str) -> str:
    """Map a requested device name to a concrete torch device string (fail-closed)."""
    name = str(device).strip().lower()
    if name in ("tpu", "xla") or name.startswith("xla:"):
        try:
            import torch_xla.core.xla_model as xm
        except ImportError as exc:
            raise RuntimeError(
                "TPU/XLA was requested but torch_xla is not installed; use a TPU runtime image"
            ) from exc
        return str(xm.xla_device())
    if name.startswith("cuda") and not torch.cuda.is_available():
        raise RuntimeError("CUDA was requested but is unavailable")
    return str(device)


def resolve_train_devices(device: str, multi_gpu: str, gpus: int) -> Tuple[str, List[str]]:
    """Return the effective multi-device mode and the device list it will use."""
    if multi_gpu == "off":
        return "off", [device]
    if _is_xla(device):
        raise ValueError("--multi-gpu supports CUDA (or CPU for testing); TPU runs on one XLA core")
    if str(device).startswith("cuda"):
        available = torch.cuda.device_count()
        count = available if gpus <= 0 else min(gpus, available)
        if gpus > available:
            print(f"notice: --gpus {gpus} requested but only {available} CUDA device(s) are visible")
        devices = [f"cuda:{index}" for index in range(count)]
    else:
        devices = [str(device)] * max(1, gpus)
    if len(devices) < 2:
        print(f"notice: --multi-gpu {multi_gpu} needs >=2 devices; found {len(devices)}, training on one device")
        return "off", devices[:1] or [device]
    return multi_gpu, devices


def export_onnx(model: nn.Module, seq_len: int, n_feat: int, path: str, opset: int = 18) -> None:
    """Export a CPU float32 copy of ``model`` and verify ONNX/PyTorch parity.

    Models trained with ``--device cuda`` keep their parameters on the GPU while
    the export input is CPU-resident, which makes torch.export fail with a
    FakeTensor device-propagation error. Exporting a detached CPU copy fixes
    that without moving or mutating the caller's model.
    """
    output = Path(path)
    output.parent.mkdir(parents=True, exist_ok=True)
    export_model = _cpu_float_copy(model)
    dummy = torch.zeros(1, seq_len, n_feat, dtype=torch.float32)
    export_kwargs = {}
    if "external_data" in inspect.signature(torch.onnx.export).parameters:
        # MT5 loads the model from one embedded resource buffer, so weights must
        # live inside the .onnx file, never in a sidecar "<name>.data" file.
        export_kwargs["external_data"] = False
    torch.onnx.export(
        export_model,
        dummy,
        str(output),
        opset_version=opset,
        input_names=["input"],
        output_names=["output"],
        do_constant_folding=True,
        verbose=False,
        dynamo=True,
        **export_kwargs,
    )
    sidecar = Path(str(output) + ".data")
    if sidecar.exists():
        raise RuntimeError(f"ONNX export wrote external weights to {sidecar}; MT5 needs a single-file model")
    _verify_onnx_parity(export_model, output, seq_len, n_feat)


def _cpu_float_copy(model: nn.Module) -> nn.Module:
    """Detached CPU float32 eval copy; the caller's model keeps its device and mode."""
    tensors = list(model.parameters()) + list(model.buffers())
    device_types = {tensor.device.type for tensor in tensors}
    if device_types <= {"cpu", "cuda"}:
        return copy.deepcopy(model).to(device="cpu", dtype=torch.float32).eval()
    # XLA tensors are not reliably deep-copyable: hop through CPU and move back.
    original = tensors[0].device
    was_training = model.training
    model.to("cpu")
    try:
        clone = copy.deepcopy(model)
    finally:
        model.to(original)
        model.train(was_training)
    return clone.to(dtype=torch.float32).eval()


def _verify_onnx_parity(model: nn.Module, path: Path, seq_len: int, n_feat: int,
                        atol: float = 1e-4, rtol: float = 1e-3) -> None:
    """Fail closed when the exported graph disagrees with the trained weights."""
    import onnxruntime as ort

    probe = torch.from_numpy(
        np.random.default_rng(1234).standard_normal((1, seq_len, n_feat)).astype(np.float32)
    )
    with torch.no_grad():
        expected = model(probe).cpu().numpy()
    # Load from bytes, as MT5 does from its resource: fails if weights are external.
    session = ort.InferenceSession(Path(path).read_bytes(), providers=["CPUExecutionProvider"])
    actual = session.run(None, {"input": probe.numpy()})[0]
    if actual.shape != expected.shape or not np.isfinite(actual).all():
        raise RuntimeError(
            f"ONNX export produced invalid output {actual.shape} for {path.name}; expected {expected.shape}"
        )
    if not np.allclose(actual, expected, atol=atol, rtol=rtol):
        diff = float(np.max(np.abs(actual - expected)))
        raise RuntimeError(f"ONNX/PyTorch parity failed for {path.name}: max_abs_diff={diff:.3e}")


def _publish_training_artifacts(
    output: Path,
    scaler_output: Path,
    temp_output: Path,
    scaler,
    raw_train_split,
    raw_val_split,
    metadata: PipelineMetadata,
    deploy_ok: bool,
    force_export: bool,
) -> None:
    output = Path(output)
    scaler_output = Path(scaler_output)
    targets = (
        output,
        output.with_suffix(".contract.npz"),
        Path(str(output) + ".trainmeta.json"),
        scaler_output,
    )
    for target in targets:
        target.parent.mkdir(parents=True, exist_ok=True)
    stage_dirs = {
        target.parent: Path(tempfile.mkdtemp(prefix=".training-stage-", dir=target.parent))
        for target in targets
    }
    backups = {}
    moved_old = []
    installed_new = []
    rollback_failed = False
    try:
        staged = {target: stage_dirs[target.parent] / target.name for target in targets}
        shutil.copyfile(temp_output, staged[output])
        np.savez_compressed(
            staged[output.with_suffix(".contract.npz")],
            sequence_length=metadata.seq_len,
            feature_count=metadata.n_features,
            class_labels=np.array([-1, 0, 1], dtype=np.int64),
            scaler_mean=scaler.mean_,
            scaler_scale=scaler.scale_,
            feature_profile=metadata.deployment_target,
        )
        save_train_meta(
            str(staged[output]), raw_train_split[4], raw_val_split[4],
            train_label_end=raw_train_split[5], seq_len=metadata.seq_len,
            feature_count=metadata.n_features, feature_profile=metadata.deployment_target,
            deployment_gate_passed=deploy_ok, forced_export=force_export,
        )
        save_scaler_to_bin(scaler, str(staged[scaler_output]))

        for target in targets:
            if target.parent not in backups:
                backups[target.parent] = Path(
                    tempfile.mkdtemp(prefix=".training-backup-", dir=target.parent)
                )
            if target.exists():
                old = backups[target.parent] / target.name
                os.replace(target, old)
                moved_old.append((old, target))
            os.replace(staged[target], target)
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
            preserved = ", ".join(str(path) for path in backups.values())
            raise RuntimeError(f"training rollback failed; backups preserved at {preserved}") from original
        raise
    finally:
        for stage in stage_dirs.values():
            shutil.rmtree(stage, ignore_errors=True)
        if not rollback_failed:
            for backup in backups.values():
                shutil.rmtree(backup, ignore_errors=True)


def instantiate_models(model_name: str, seq_len: int, n_feat: int) -> Dict[str, nn.Module]:
    candidates: Dict[str, nn.Module] = {}
    if model_name in ("mlp", "ensemble"):
        candidates["mlp"] = SequenceMLP(seq_len=seq_len, n_features=n_feat)
    if model_name in ("patchtst", "ensemble"):
        candidates["patchtst"] = PatchTST(seq_len=seq_len, n_features=n_feat)
    if model_name in ("itransformer", "ensemble"):
        candidates["itransformer"] = iTransformer(seq_len=seq_len, n_features=n_feat)
    return candidates


def build_loader(split, batch_size: int, shuffle: bool):
    from data_pipeline import TradingDataset
    from torch.utils.data import DataLoader

    return DataLoader(TradingDataset(*split[:4]), batch_size=batch_size, shuffle=shuffle, drop_last=False)


def train_candidate(
    name: str,
    model: nn.Module,
    train_split,
    val_split,
    metadata: PipelineMetadata,
    epochs: int,
    batch_size: int,
    lr: float,
    weight_decay: float,
    device: str,
    patience_limit: int = 20,
    history: Optional[List[dict]] = None,
    ddp_devices: Optional[List[str]] = None,
) -> Tuple[float, nn.Module]:
    """Train one candidate; append one record per epoch to ``history`` when given.

    With ``ddp_devices`` (two or more), the candidate is trained with
    DistributedDataParallel across those devices instead (same selection rule:
    best validation IC with early-stopping patience).
    """
    if ddp_devices is not None and len(ddp_devices) > 1:
        return _train_candidate_ddp(
            name, model, train_split, val_split, metadata, epochs, batch_size, lr,
            weight_decay, ddp_devices, patience_limit, history,
        )
    train_loader = build_loader(train_split, batch_size=batch_size, shuffle=True)
    val_loader = build_loader(val_split, batch_size=batch_size, shuffle=False)

    criterion = _weighted_criterion(train_split[1], device)
    model = model.to(device)
    optimizer, scheduler = _optimizer_and_schedule(model, lr, weight_decay, epochs, len(train_loader))
    tracker = _EpochTracker(name, epochs, patience_limit, history)
    tracker.banner(model, train_split, val_split, len(train_loader), device)
    for epoch in range(epochs):
        tracker.start_epoch(optimizer)
        loss = train_epoch(model, train_loader, optimizer, scheduler, criterion, device)
        val_ic = compute_ic(model, val_loader, device)
        if tracker.end_epoch(epoch, loss, val_ic, model):
            break

    if tracker.best_state is not None:
        model.load_state_dict(tracker.best_state)
    tracker.finish(metadata)
    return tracker.best_val_ic, model


def _weighted_criterion(y_train, device: str) -> nn.Module:
    counts = np.bincount(np.asarray(y_train), minlength=3)
    class_weights = torch.tensor(1.0 / np.maximum(counts, 1), dtype=torch.float32, device=device)
    return nn.CrossEntropyLoss(weight=class_weights, reduction="none")


def _optimizer_and_schedule(model: nn.Module, lr: float, weight_decay: float, epochs: int, steps: int):
    optimizer = torch.optim.AdamW(model.parameters(), lr=lr, weight_decay=weight_decay)
    scheduler = torch.optim.lr_scheduler.OneCycleLR(
        optimizer,
        max_lr=lr,
        total_steps=max(1, epochs * max(1, steps)),
        pct_start=0.15,
    )
    return optimizer, scheduler


class _EpochTracker:
    """Best-IC selection, patience, per-epoch history and progress lines."""

    def __init__(self, name: str, epochs: int, patience_limit: int, history: Optional[List[dict]]):
        self.name = name
        self.epochs = epochs
        self.patience_limit = patience_limit
        self.history = history
        self.best_state = None
        self.best_val_ic = -1e9
        self.best_epoch = 0
        self.patience = 0
        self.run_start = time.perf_counter()
        self._epoch_start = self.run_start
        self._lr = 0.0

    def banner(self, model, train_split, val_split, batches: int, device: str, extra: str = "") -> None:
        counts = np.bincount(np.asarray(train_split[1]), minlength=3)
        n_params = sum(p.numel() for p in model.parameters())
        print(f"\n--- Training {self.name} on {device}{extra} ---")
        print(
            f"  params={n_params:,} train_rows={len(train_split[1]):,} val_rows={len(val_split[1]):,} "
            f"batches/epoch={batches} max_epochs={self.epochs} patience={self.patience_limit}"
        )
        print(f"  train_class_counts SELL={counts[0]:,} NEUTRAL={counts[1]:,} BUY={counts[2]:,}")
        self.run_start = time.perf_counter()

    def start_epoch(self, optimizer) -> None:
        self._epoch_start = time.perf_counter()
        self._lr = float(optimizer.param_groups[0]["lr"])

    def end_epoch(self, epoch: int, loss: float, val_ic: float, model: nn.Module) -> bool:
        """Record one epoch; return True when early stopping triggers."""
        improved = val_ic > self.best_val_ic
        if improved:
            self.best_val_ic = val_ic
            self.best_epoch = epoch + 1
            self.best_state = {k: v.detach().cpu().clone() for k, v in model.state_dict().items()}
            self.patience = 0
        else:
            self.patience += 1
        now = time.perf_counter()
        epoch_seconds = now - self._epoch_start
        elapsed = now - self.run_start
        eta_max = (self.epochs - epoch - 1) * elapsed / (epoch + 1)
        if self.history is not None:
            self.history.append({
                "epoch": epoch + 1, "loss": float(loss), "val_ic": float(val_ic),
                "best_val_ic": float(self.best_val_ic), "lr": self._lr,
                "seconds": round(epoch_seconds, 3), "improved": bool(improved),
            })
        print(
            f"  [{self.name}] epoch {epoch + 1:03d}/{self.epochs:03d} loss={loss:.4e} "
            f"val_ic={val_ic:+.4f} best={self.best_val_ic:+.4f}@{self.best_epoch:03d} "
            f"lr={self._lr:.2e} patience={self.patience}/{self.patience_limit} "
            f"{epoch_seconds:5.1f}s elapsed={_fmt_duration(elapsed)} eta_max={_fmt_duration(eta_max)}"
            f"{'  *' if improved else ''}"
        )
        if self.patience >= self.patience_limit:
            print(f"  [{self.name}] early_stop epoch={epoch + 1} patience={self.patience_limit}")
            return True
        return False

    def finish(self, metadata) -> None:
        print(
            f"  [{self.name}] final_val_ic={self.best_val_ic:.4f} best_epoch={self.best_epoch} "
            f"time={_fmt_duration(time.perf_counter() - self.run_start)} "
            f"annualization={metadata.annualization:.1f}"
        )


# --------------------------------------------------------------------------- #
# Multi-device training                                                       #
#   pool: independent models (ensemble candidates, CPCV folds) run            #
#         concurrently, one worker process per GPU. Per-model numerics match   #
#         single-device training; only wall-clock changes.                    #
#   ddp:  one model at a time, DistributedDataParallel across all GPUs with   #
#         the global batch size preserved (per-rank batch = batch // world).  #
# Arrays travel through .npy memmaps on local disk, never through pickles.    #
# --------------------------------------------------------------------------- #

_WORKER_DEVICE: Optional[str] = None


def _save_arrays(directory: Path, prefix: str, arrays) -> List[str]:
    paths = []
    for index, array in enumerate(arrays):
        path = Path(directory) / f"{prefix}_{index}.npy"
        np.save(path, np.asarray(array))
        paths.append(str(path))
    return paths


def _load_split(spec: dict):
    arrays = [np.load(path, mmap_mode="r") for path in spec["paths"]]
    index = spec.get("idx")
    arrays = [np.asarray(a[index]) if index is not None else np.asarray(a) for a in arrays]
    if spec.get("scaler") is not None:
        arrays[0] = transform_fold_features(arrays[0], spec["scaler"])
    return tuple(arrays)


def _pool_worker_init(device_queue) -> None:
    global _WORKER_DEVICE
    _WORKER_DEVICE = device_queue.get()
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(line_buffering=True)
    if _WORKER_DEVICE.startswith("cuda"):
        torch.cuda.set_device(_WORKER_DEVICE)


def _pool_train_job(job: dict) -> dict:
    device = _WORKER_DEVICE or "cpu"
    torch.manual_seed(job["seed"])
    np.random.seed(job["seed"])
    model = torch.load(job["model_path"], weights_only=False)
    history: List[dict] = []
    started = time.perf_counter()
    val_ic, trained = train_candidate(
        name=job["name"],
        model=model,
        train_split=_load_split(job["train"]),
        val_split=_load_split(job["val"]),
        metadata=types.SimpleNamespace(annualization=job["annualization"]),
        epochs=job["epochs"],
        batch_size=job["batch_size"],
        lr=job["lr"],
        weight_decay=job["weight_decay"],
        device=device,
        patience_limit=job["patience"],
        history=history,
    )
    torch.save({k: v.detach().cpu() for k, v in trained.state_dict().items()}, job["result_path"])
    if job.get("export_path"):
        export_onnx(trained, job["seq_len"], job["n_features"], job["export_path"])
    return {
        "name": job["name"], "val_ic": float(val_ic), "history": history, "device": device,
        "seconds": round(time.perf_counter() - started, 1), "result_path": job["result_path"],
    }


def run_device_pool(jobs: List[dict], devices: List[str]) -> Dict[str, dict]:
    """Run independent training jobs concurrently, one worker process per device."""
    from concurrent.futures import ProcessPoolExecutor, as_completed

    context = torch.multiprocessing.get_context("spawn")
    device_queue = context.Queue()
    for device in devices:
        device_queue.put(device)
    print(f"\n[pool] {len(jobs)} job(s) across {len(devices)} device(s): {', '.join(devices)}")
    results: Dict[str, dict] = {}
    with ProcessPoolExecutor(
        max_workers=len(devices), mp_context=context,
        initializer=_pool_worker_init, initargs=(device_queue,),
    ) as pool:
        futures = {pool.submit(_pool_train_job, job): job["name"] for job in jobs}
        for future in as_completed(futures):
            result = future.result()
            results[result["name"]] = result
            print(
                f"[pool] done {len(results)}/{len(jobs)}: {result['name']} on {result['device']} "
                f"val_ic={result['val_ic']:.4f} time={_fmt_duration(result['seconds'])}"
            )
    return results


def _make_job(name, model, work_dir: Path, train_spec, val_spec, args, metadata, seed, export_path=None):
    model_path = work_dir / f"{name}.model.pt"
    torch.save(_cpu_float_copy(model).train(), model_path)
    return {
        "name": name, "model_path": str(model_path), "train": train_spec, "val": val_spec,
        "epochs": args.epochs, "batch_size": args.batch_size, "lr": args.lr,
        "weight_decay": args.weight_decay, "patience": args.patience, "seed": seed,
        "annualization": metadata.annualization, "seq_len": metadata.seq_len,
        "n_features": metadata.n_features, "result_path": str(work_dir / f"{name}.result.pt"),
        "export_path": None if export_path is None else str(export_path),
    }


def _pool_cpcv_folds(arrays, best_name, metadata, args, devices, fold_dir: Path):
    """Train every CPCV fold model concurrently; return a run_cpcv fold callback.

    Folds come from the same ``cpcv_folds`` call run_cpcv makes, and each fold
    keeps the sequential path's contract: purged fit/val split, a scaler fit on
    raw fit rows only, and an ONNX export of the best-validation weights. The
    callback refuses any fold whose train rows differ from the prebuilt one.
    """
    starts_ns = np.asarray(arrays[4], dtype="datetime64[ns]").astype(np.int64)
    label_ends_ns = np.asarray(arrays[5], dtype="datetime64[ns]").astype(np.int64)
    folds = cpcv_folds(starts_ns, label_ends_ns, n_splits=args.cpcv_splits)
    work_dir = Path(tempfile.mkdtemp(prefix="cpcv_pool_"))
    try:
        raw_paths = _save_arrays(work_dir, "raw", arrays[:4])
        jobs, prepared = [], {}
        for fold_no, (train_idx, _test_idx) in enumerate(folds):
            fit_idx, val_idx = purged_time_split_indices(
                train_idx, arrays[4], arrays[5], validation_ratio=0.15
            )
            fold_scaler = fit_fold_feature_scaler(arrays[0], fit_idx)
            name = f"{best_name}-fold{fold_no}"
            print(f"[cpcv] fold {fold_no + 1}/{len(folds)} fit_rows={len(fit_idx):,} val_rows={len(val_idx):,}")
            fold_model = instantiate_models(best_name, metadata.seq_len, metadata.n_features)[best_name]
            jobs.append(_make_job(
                name, fold_model, work_dir,
                {"paths": raw_paths, "idx": fit_idx, "scaler": fold_scaler},
                {"paths": raw_paths, "idx": val_idx, "scaler": fold_scaler},
                args, metadata, seed=1000 + fold_no,
                export_path=Path(fold_dir) / f"fold_{fold_no}.onnx",
            ))
            prepared[fold_no] = (str(Path(fold_dir) / f"fold_{fold_no}.onnx"), fold_scaler, train_idx)
        run_device_pool(jobs, devices)
    finally:
        shutil.rmtree(work_dir, ignore_errors=True)

    def prebuilt_fold_model_path(fold_no: int, train_idx: np.ndarray):
        path, fold_scaler, expected_idx = prepared[fold_no]
        if not np.array_equal(expected_idx, train_idx):
            raise RuntimeError(f"CPCV fold {fold_no} rows differ from the pooled training plan")
        return path, fold_scaler

    return prebuilt_fold_model_path


def _train_candidate_ddp(name, model, train_split, val_split, metadata, epochs, batch_size, lr,
                         weight_decay, devices, patience_limit, history):
    work_dir = Path(tempfile.mkdtemp(prefix="ddp_"))
    try:
        model_path = work_dir / "model.pt"
        torch.save(_cpu_float_copy(model).train(), model_path)
        spec = {
            "name": name, "devices": list(devices), "model_path": str(model_path),
            "train": {"paths": _save_arrays(work_dir, "train", train_split[:4])},
            "val": {"paths": _save_arrays(work_dir, "val", val_split[:4])},
            "epochs": epochs, "batch_size": batch_size, "lr": lr, "weight_decay": weight_decay,
            "patience": patience_limit, "annualization": metadata.annualization, "seed": 42,
            "init_method": (work_dir / "ddp_rendezvous").resolve().as_uri(),
            "result_path": str(work_dir / "result.pt"),
        }
        torch.multiprocessing.spawn(_ddp_worker, args=(len(devices), spec), nprocs=len(devices), join=True)
        result = torch.load(spec["result_path"], weights_only=False)
    finally:
        shutil.rmtree(work_dir, ignore_errors=True)
    if history is not None:
        history.extend(result["history"])
    model.load_state_dict(result["state_dict"])
    return result["best_val_ic"], model.to(devices[0])


def _ddp_worker(rank: int, world: int, spec: dict) -> None:
    import torch.distributed as dist
    from torch.nn.parallel import DistributedDataParallel
    from torch.utils.data import DataLoader
    from torch.utils.data.distributed import DistributedSampler
    from data_pipeline import TradingDataset

    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(line_buffering=True)
    device = spec["devices"][rank]
    is_cuda = device.startswith("cuda")
    if is_cuda:
        torch.cuda.set_device(device)
    dist.init_process_group(
        "nccl" if is_cuda else "gloo", init_method=spec["init_method"], rank=rank, world_size=world,
    )
    try:
        torch.manual_seed(spec["seed"])
        model = torch.load(spec["model_path"], weights_only=False).to(device)
        ddp_model = DistributedDataParallel(model, device_ids=[torch.device(device)] if is_cuda else None)
        train_split = _load_split(spec["train"])
        val_split = _load_split(spec["val"])
        dataset = TradingDataset(*train_split[:4])
        sampler = DistributedSampler(dataset, num_replicas=world, rank=rank, shuffle=True, seed=spec["seed"])
        per_rank_batch = max(1, spec["batch_size"] // world)
        loader = DataLoader(dataset, batch_size=per_rank_batch, sampler=sampler, drop_last=False)
        val_loader = build_loader(val_split, batch_size=spec["batch_size"], shuffle=False)
        criterion = _weighted_criterion(train_split[1], device)
        optimizer, scheduler = _optimizer_and_schedule(
            ddp_model, spec["lr"], spec["weight_decay"], spec["epochs"], len(loader),
        )
        history: List[dict] = []
        tracker = _EpochTracker(spec["name"], spec["epochs"], spec["patience"], history)
        if rank == 0:
            tracker.banner(model, train_split, val_split, len(loader), device,
                           extra=f" (DDP x{world}, per-rank batch {per_rank_batch})")
        else:
            sys.stdout = open(os.devnull, "w")  # only rank 0 reports progress
        for epoch in range(spec["epochs"]):
            sampler.set_epoch(epoch)
            tracker.start_epoch(optimizer)
            loss = train_epoch(ddp_model, loader, optimizer, scheduler, criterion, device)
            shared = torch.tensor([loss, 0.0], dtype=torch.float64, device=device)
            if rank == 0:
                shared[1] = compute_ic(model, val_loader, device)
            loss_sum = torch.tensor([loss], dtype=torch.float64, device=device)
            dist.all_reduce(loss_sum)
            dist.broadcast(shared, src=0)
            if tracker.end_epoch(epoch, float(loss_sum.item()) / world, float(shared[1].item()), model):
                break
        if rank == 0:
            tracker.finish(types.SimpleNamespace(annualization=spec["annualization"]))
            torch.save(
                {"best_val_ic": tracker.best_val_ic, "state_dict": tracker.best_state, "history": history},
                spec["result_path"],
            )
        dist.barrier()
    finally:
        dist.destroy_process_group()


def _fmt_duration(seconds: float) -> str:
    seconds = int(max(0.0, seconds))
    hours, rest = divmod(seconds, 3600)
    minutes, secs = divmod(rest, 60)
    return f"{hours:d}:{minutes:02d}:{secs:02d}"


def _json_safe(value):
    if isinstance(value, dict):
        return {str(k): _json_safe(v) for k, v in value.items()}
    if isinstance(value, (list, tuple)):
        return [_json_safe(v) for v in value]
    if isinstance(value, np.ndarray):
        return _json_safe(value.tolist())
    if isinstance(value, (np.floating, float)):
        value = float(value)
        return value if np.isfinite(value) else None
    if isinstance(value, (np.integer,)):
        return int(value)
    if isinstance(value, (np.bool_,)):
        return bool(value)
    if isinstance(value, Path):
        return str(value)
    return value


_ACTIVE_RUN: dict = {}


def write_run_summary(path: Path, summary: dict) -> None:
    """Atomically write the diagnostic run summary (never a deployment artifact)."""
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    temp = path.with_name(path.name + ".tmp")
    temp.write_text(json.dumps(_json_safe(summary), indent=2), encoding="utf-8")
    os.replace(temp, path)


def save_recovery_checkpoint(path: Path, model: nn.Module, model_name: str, metadata, extra: dict) -> None:
    """Save the selected model's CPU weights so an export/CPCV failure keeps the training work."""
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    temp = path.with_name(path.name + ".tmp")
    torch.save(
        {
            "model_name": model_name,
            "seq_len": int(metadata.seq_len),
            "n_features": int(metadata.n_features),
            "state_dict": {k: v.detach().cpu().clone() for k, v in model.state_dict().items()},
            "note": "Recovery checkpoint only; not a deployable or gate-approved artifact.",
            **_json_safe(extra),
        },
        temp,
    )
    os.replace(temp, path)


def validate_deployment_target(args, seq_len: int, n_features=None) -> None:
    if args.family_id != -1:
        raise ValueError("This universal trainer does not support Deriv family models")
    if args.deployment_target == "python-bridge":
        expected = (PYTHON_BASE_SEQUENCE_LENGTH, PYTHON_BASE_FEATURE_COUNT)
    elif args.deployment_target == "mt5-onnx":
        expected = (AI_ONNX_SEQ_LEN, AI_FEATURE_VECTOR_SIZE)
    else:
        raise ValueError(f"Unsupported deployment target: {args.deployment_target}")
    if seq_len != expected[0] or (n_features is not None and n_features != expected[1]):
        raise ValueError(
            f"{args.deployment_target} requires sequence/features {expected}, "
            f"got {(seq_len, n_features)}"
        )


def main() -> None:
    parser = argparse.ArgumentParser(description="Train an ONNX-exportable universal sequence model.")
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--csv", "--data", dest="csv")
    source.add_argument("--manifest", help="Native70 export directory or manifest.json")
    parser.add_argument("--model", default="patchtst", choices=["mlp", "patchtst", "itransformer", "ensemble"])
    parser.add_argument("--seq-len", type=int, default=60)
    parser.add_argument("--epochs", type=int, default=60)
    parser.add_argument("--batch-size", type=int, default=64)
    parser.add_argument("--lr", type=float, default=3e-4)
    parser.add_argument("--weight-decay", type=float, default=1e-4)
    parser.add_argument("--output", default="Python/model.onnx")
    parser.add_argument("--deployment-target", choices=["python-bridge", "mt5-onnx"],
                        default="python-bridge")
    parser.add_argument("--scaler-output", default=None)
    parser.add_argument("--device", default="cpu")
    parser.add_argument("--max-ingest-memory-gb", type=float, default=4.0)
    parser.add_argument("--max-sequence-memory-gb", type=float, default=8.0)
    parser.add_argument("--k", type=float, default=1.5)
    parser.add_argument("--vert", type=int, default=20)
    parser.add_argument("--cpcv-splits", type=int, default=6)
    parser.add_argument("--patience", type=int, default=20,
                        help="Early-stopping patience in epochs without validation-IC improvement.")
    parser.add_argument("--multi-gpu", choices=["off", "pool", "ddp"], default="off",
                        help="pool: train independent models (candidates, CPCV folds) concurrently, "
                             "one per GPU; ddp: DistributedDataParallel per model across GPUs.")
    parser.add_argument("--gpus", type=int, default=0,
                        help="Devices for --multi-gpu (0 = all visible CUDA devices).")
    parser.add_argument("--min-val-ic", "--min-ic", dest="min_val_ic", type=float, default=0.02,
                        help="Minimum validation IC required for export.")
    parser.add_argument("--force-export", action="store_true")
    parser.add_argument("--family-id", type=int, default=-1,
                        help="Deriv family ID is unsupported by this universal trainer")
    args = parser.parse_args()
    if args.patience < 1:
        raise ValueError("--patience must be at least 1")

    # Line-buffer stdout so notebook/subprocess logs stream epoch progress live
    # instead of arriving in one block when the process exits.
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(line_buffering=True)
    run_started = time.perf_counter()
    requested_device = args.device
    args.device = resolve_device(args.device)
    multi_gpu_mode, train_devices = resolve_train_devices(args.device, args.multi_gpu, args.gpus)
    if multi_gpu_mode != "off":
        args.device = train_devices[0]
    ddp_devices = train_devices if multi_gpu_mode == "ddp" else None
    gpu_names = (
        [torch.cuda.get_device_name(torch.device(d)) for d in dict.fromkeys(train_devices)]
        if str(args.device).startswith("cuda")
        else []
    )
    gpu_name = ", ".join(gpu_names) or None
    print(
        f"torch={torch.__version__} device={args.device} (requested {requested_device}) "
        f"multi_gpu={multi_gpu_mode} devices={train_devices}"
        f"{f' gpu={gpu_name}' if gpu_name else ''}\n"
        f"model={args.model} epochs={args.epochs} batch={args.batch_size} lr={args.lr:g} "
        f"patience={args.patience}"
    )

    torch.manual_seed(42)
    np.random.seed(42)

    seq_len = args.seq_len
    validate_deployment_target(args, seq_len)
    expected_feature_count = (
        PYTHON_BASE_FEATURE_COUNT
        if args.deployment_target == "python-bridge"
        else AI_FEATURE_VECTOR_SIZE
    )

    scaler_output = args.scaler_output
    if scaler_output is None:
        scaler_output = str(Path(args.output).with_name("scaler.bin"))

    if args.max_ingest_memory_gb <= 0 or args.max_sequence_memory_gb <= 0:
        raise ValueError("Training memory limits must be positive")
    if args.manifest:
        if args.deployment_target != "mt5-onnx":
            raise ValueError("Native manifests require --deployment-target mt5-onnx")
        training_frames = iter_native_symbol_frames(
            args.manifest,
            max_ingest_bytes=int(args.max_ingest_memory_gb * 1_000_000_000),
        )
    else:
        if args.deployment_target == "mt5-onnx":
            raise ValueError("Native70 training requires --manifest for canonical verification")
        training_frames = pd.read_csv(args.csv)
    raw_train_split, raw_val_split, raw_test_split, annualization = build_dataset_splits(
        training_frames,
        seq_len=seq_len,
        k=args.k,
        vertical_bars=args.vert,
        family_id=args.family_id,
        expected_feature_count=expected_feature_count,
        max_sequence_bytes=int(args.max_sequence_memory_gb * 1_000_000_000),
    )
    validate_deployment_target(args, seq_len, raw_train_split[0].shape[2])
    train_split, val_split, test_split, scaler = _scale_splits(
        raw_train_split, raw_val_split, raw_test_split
    )
    metadata = PipelineMetadata(
        seq_len=seq_len,
        n_features=train_split[0].shape[2],
        train_size=len(train_split[0]),
        val_size=len(val_split[0]),
        test_size=len(test_split[0]),
        annualization=annualization,
        scaler_path=scaler_output,
        feature_profile=args.deployment_target,
    )

    print(
        f"train={metadata.train_size} val={metadata.val_size} test={metadata.test_size} "
        f"features={metadata.n_features} annualization={metadata.annualization:.1f}"
    )

    summary_path = Path(str(args.output) + ".run_summary.json")
    checkpoint_path = Path(args.output).with_suffix(".selected.pt")
    run_summary = {
        "status": "training",
        "started_utc": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "args": vars(args),
        "torch": torch.__version__,
        "gpu": gpu_name,
        "requested_device": requested_device,
        "multi_gpu": {"mode": multi_gpu_mode, "devices": train_devices},
        "data": {
            "train": metadata.train_size, "val": metadata.val_size, "test": metadata.test_size,
            "features": metadata.n_features, "seq_len": metadata.seq_len,
            "annualization": metadata.annualization,
            "train_class_counts": np.bincount(train_split[1], minlength=3),
        },
        "candidates": {},
        "note": "Diagnostic record only; deployment artifacts are governed by the gate.",
    }
    _ACTIVE_RUN.update(path=summary_path, summary=run_summary, started=run_started)
    write_run_summary(summary_path, run_summary)

    candidates = instantiate_models(args.model, metadata.seq_len, metadata.n_features)
    best_name = ""
    best_val_ic = -1e9
    best_model = None

    pool_results = None
    pool_dir = None
    if multi_gpu_mode == "pool" and len(candidates) > 1:
        pool_dir = Path(tempfile.mkdtemp(prefix="train_pool_"))
        train_spec = {"paths": _save_arrays(pool_dir, "train", train_split[:4])}
        val_spec = {"paths": _save_arrays(pool_dir, "val", val_split[:4])}
        pool_results = run_device_pool(
            [
                _make_job(name, model, pool_dir, train_spec, val_spec, args, metadata, seed=42 + index)
                for index, (name, model) in enumerate(candidates.items())
            ],
            train_devices,
        )

    for name, model in candidates.items():
        candidate_history: List[dict] = []
        candidate_started = time.perf_counter()
        if pool_results is not None:
            pooled = pool_results[name]
            model.load_state_dict(torch.load(pooled["result_path"], weights_only=True))
            val_ic, trained = pooled["val_ic"], model.to(args.device)
            candidate_history = pooled["history"]
            candidate_seconds = pooled["seconds"]
        else:
            val_ic, trained = train_candidate(
                name=name,
                model=model,
                train_split=train_split,
                val_split=val_split,
                metadata=metadata,
                epochs=args.epochs,
                batch_size=args.batch_size,
                lr=args.lr,
                weight_decay=args.weight_decay,
                device=args.device,
                patience_limit=args.patience,
                history=candidate_history,
                ddp_devices=ddp_devices,
            )
            candidate_seconds = round(time.perf_counter() - candidate_started, 1)
        improved_epochs = [row["epoch"] for row in candidate_history if row["improved"]]
        run_summary["candidates"][name] = {
            "best_val_ic": val_ic,
            "best_epoch": max(improved_epochs, default=0),
            "epochs_run": len(candidate_history),
            "seconds": candidate_seconds,
            "history": candidate_history,
        }
        write_run_summary(summary_path, run_summary)
        if val_ic > best_val_ic:
            best_name = name
            best_val_ic = val_ic
            best_model = trained

    if pool_dir is not None:
        shutil.rmtree(pool_dir, ignore_errors=True)
    if best_model is None:
        raise RuntimeError("No model candidates were trained.")
    test_loader = build_loader(test_split, batch_size=args.batch_size, shuffle=False)
    best_test_ic = compute_ic(best_model, test_loader, args.device)
    print(f"selected={best_name} val_ic={best_val_ic:.4f} holdout_test_ic={best_test_ic:.4f}")
    print("\nCandidate summary:")
    print(f"  {'model':<14}{'best_val_ic':>12}{'best_epoch':>12}{'epochs':>8}{'time':>10}")
    for name, record in run_summary["candidates"].items():
        marker = "  <- selected" if name == best_name else ""
        print(
            f"  {name:<14}{record['best_val_ic']:>12.4f}{record['best_epoch']:>12d}"
            f"{record['epochs_run']:>8d}{_fmt_duration(record['seconds']):>10}{marker}"
        )
    run_summary.update(
        status="selected", selected=best_name, val_ic=best_val_ic, holdout_test_ic=best_test_ic,
    )
    save_recovery_checkpoint(
        checkpoint_path, best_model, best_name, metadata,
        {"val_ic": best_val_ic, "holdout_test_ic": best_test_ic},
    )
    run_summary["recovery_checkpoint"] = checkpoint_path
    write_run_summary(summary_path, run_summary)
    print(f"recovery_checkpoint={checkpoint_path}\nrun_summary={summary_path}")

    temp_output = Path(args.output).with_suffix(".tmp.onnx")
    export_onnx(best_model, metadata.seq_len, metadata.n_features, str(temp_output))
    print(f"onnx_export=ok parity=ok path={temp_output}")

    arrays = raw_train_split
    X_all, _, _, returns_all, timestamps_all, label_end_timestamps_all = arrays

    fold_dir = Path(tempfile.mkdtemp(prefix="cpcv_folds_"))

    def fold_model_path(fold_no: int, train_idx: np.ndarray) -> object:
        fit_idx, val_idx = purged_time_split_indices(
            train_idx, arrays[4], arrays[5], validation_ratio=0.15
        )
        fold_scaler = fit_fold_feature_scaler(arrays[0], fit_idx)
        fit_split = tuple(a[fit_idx] for a in arrays)
        val_split_fold = tuple(a[val_idx] for a in arrays)
        fit_split = (transform_fold_features(arrays[0][fit_idx], fold_scaler), *fit_split[1:])
        val_split_fold = (transform_fold_features(arrays[0][val_idx], fold_scaler), *val_split_fold[1:])
        print(
            f"\n=== CPCV fold {fold_no + 1}: fit_rows={len(fit_idx):,} "
            f"val_rows={len(val_idx):,} model={best_name} ==="
        )
        fold_model = instantiate_models(best_name, metadata.seq_len, metadata.n_features)[best_name]
        _, trained = train_candidate(
            name=f"{best_name}-fold{fold_no}",
            model=fold_model,
            train_split=fit_split,
            val_split=val_split_fold,
            metadata=metadata,
            epochs=args.epochs,
            batch_size=args.batch_size,
            lr=args.lr,
            weight_decay=args.weight_decay,
            device=args.device,
            patience_limit=args.patience,
            ddp_devices=ddp_devices,
        )
        path = str(fold_dir / f"fold_{fold_no}.onnx")
        export_onnx(trained, metadata.seq_len, metadata.n_features, path)
        return path, fold_scaler

    try:
        fold_callback = fold_model_path
        if multi_gpu_mode == "pool":
            fold_callback = _pool_cpcv_folds(
                arrays, best_name, metadata, args, train_devices, fold_dir,
            )
        cpcv = run_cpcv(
            X=X_all,
            bar_returns=returns_all,
            timestamps=timestamps_all,
            label_end_timestamps=label_end_timestamps_all,
            fold_model_path=fold_callback,
            n_splits=args.cpcv_splits,
            annualization=metadata.annualization,
        )
    finally:
        shutil.rmtree(fold_dir, ignore_errors=True)

    run_summary["cpcv"] = {
        key: cpcv[key] for key in ("sharpe_ratios", "mean_sr", "p10_sr", "psr", "deploy_gate")
    }
    deploy_ok = best_val_ic >= args.min_val_ic and cpcv["deploy_gate"]
    run_summary["deploy_gate"] = {
        "passed": deploy_ok, "val_ic": best_val_ic, "min_val_ic": args.min_val_ic,
        "cpcv_pass": cpcv["deploy_gate"], "force_export": args.force_export,
    }
    if deploy_ok or args.force_export:
        output = Path(args.output)
        _publish_training_artifacts(
            output=output,
            scaler_output=Path(scaler_output),
            temp_output=temp_output,
            scaler=scaler,
            raw_train_split=raw_train_split,
            raw_val_split=raw_val_split,
            metadata=metadata,
            deploy_ok=deploy_ok,
            force_export=args.force_export,
        )
        temp_output.unlink(missing_ok=True)
        run_summary.update(status="exported", exported=output)
        run_summary["total_seconds"] = round(time.perf_counter() - run_started, 1)
        write_run_summary(summary_path, run_summary)
        print(
            f"exported={output} model={best_name} val_ic={best_val_ic:.4f} "
            f"test_ic={best_test_ic:.4f} force_export={args.force_export}"
        )
    else:
        temp_output.unlink(missing_ok=True)
        run_summary["status"] = "gate_failed"
        raise SystemExit(
            f"Deployment gate failed: val_ic={best_val_ic:.4f} min_val_ic={args.min_val_ic:.4f} "
            f"cpcv_pass={cpcv['deploy_gate']}"
        )


def run_cli() -> None:
    """Run ``main`` and record a failed/gate-failed outcome in the run summary."""
    _ACTIVE_RUN.clear()
    try:
        main()
    except BaseException as exc:
        summary = _ACTIVE_RUN.get("summary")
        if summary is not None:
            if summary.get("status") not in ("exported", "gate_failed"):
                summary.update(status="failed", error=f"{type(exc).__name__}: {exc}")
            summary["total_seconds"] = round(time.perf_counter() - _ACTIVE_RUN["started"], 1)
            try:
                write_run_summary(_ACTIVE_RUN["path"], summary)
            except Exception as write_error:  # never mask the original failure
                print(f"run_summary_write_failed={write_error}", file=sys.stderr)
        raise


if __name__ == "__main__":
    run_cli()
