from __future__ import annotations

import argparse
import hmac
import json
import pickle
import os

from safe_pickle import safe_pickle_load
import threading
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, Optional

import numpy as np
import onnxruntime as ort
import zmq

# Import HTTP server dependencies
try:
    from fastapi import FastAPI, Request, HTTPException
    from fastapi.responses import JSONResponse
    import uvicorn
    HAS_HTTP = True
except ImportError:
    HAS_HTTP = False
    print("Warning: FastAPI/uvicorn not installed. HTTP server will be disabled.")

from doubleadapt_bridge import DoubleAdaptBridge
from maml_ppo_bridge import RegimeAwarePolicy
from data_pipeline import get_feature_count, BASE_FEATURE_COUNT, DERIV_FAMILY_COUNT

# Family ID mapping aligned with MQL5 ENUM_DERIV_FAMILY
FAMILY_IDS = {
    "CRASH": 0, "BOOM": 0,
    "VOLATILITY": 1, "SFX VOL": 1, "FX VOL": 1,
    "STEP": 2,
    "JUMP": 3,
    "DEX": 4,
    "MULTISTEP": 5, "MULTI STEP": 5,
    "EXPONENTIAL": 6, "GROWTH": 6,
    "HYBRID": 7,
    "RANGE BREAK": 8,
    "SKEW STEP": 9,
    "VOL SWITCH": 10,
    "DRIFT SWITCH": 11,
    "TREK": 12,
    "TACTICAL": 13,
    "DERIVED": 14,
    "STABLE SPREAD": 15,
    "PAIRS ARBITRAGE": 16,
    "SPOT VOLATILITY": 17,
}

FAMILY_PREFIXES = [
    "crashboom", "volatility", "step", "jump", "dex",
    "multistep", "exponential", "hybrid", "rangebreak",
    "skewstep", "volswitch", "driftswitch", "trek",
    "tactical", "derived", "stablespread", "pairsarbitrage", "spotvolatility",
]

FAMILY_NAMES = [
    "CrashBoom", "Volatility", "Step", "Jump", "DEX",
    "MultiStep", "Exponential", "Hybrid", "RangeBreak",
    "SkewStep", "VolSwitch", "DriftSwitch", "Trek",
    "Tactical", "Derived", "StableSpread", "PairsArbitrage", "SpotVolatility",
]

# Batch 103: Asset class mapping aligned with MQL5 ENUM_ASSET_CLASS
ASSET_CLASS_NAMES = {
    0: "forex",
    1: "metals",
    2: "indices",
    3: "energies",
    4: "deriv_crashboom",
    5: "deriv_volatility",
    6: "deriv_step",
    7: "deriv_jump",
    8: "deriv_dex",
    9: "universal",
}

ASSET_CLASS_FEATURE_COUNTS = {
    0: 60,   # Forex: 57 + 3
    1: 61,   # Metals: 57 + 4
    2: 61,   # Indices: 57 + 4
    3: 60,   # Energies: 57 + 3
    4: 70,   # Deriv CrashBoom
    5: 70,   # Deriv Volatility
    6: 70,   # Deriv Step
    7: 70,   # Deriv Jump
    8: 70,   # Deriv DEX
    9: 57,   # Universal
}


class SignalServer:
    def __init__(self, patchtst_onnx: str = "", lgbm_pkl: str = "", stacker_pkl: str = "",
                 model_dir: str = "",
                 zmq_port: int = 5555, http_port: int = 8000,
                 enable_http: bool = True, heartbeat_timeout: int = 30) -> None:
        if enable_http and not HAS_HTTP:
            raise RuntimeError("HTTP transport requested but FastAPI/uvicorn are unavailable")
        # Universal model (backward compatible)
        self.sess: Optional[ort.InferenceSession] = None
        self.input_name: str = ""
        self.lgbm: Any = None
        self.stacker: Any = None
        self._has_universal = False

        if patchtst_onnx and lgbm_pkl and stacker_pkl:
            self.sess = ort.InferenceSession(patchtst_onnx)
            self.input_name = self.sess.get_inputs()[0].name
            self.lgbm = safe_pickle_load(lgbm_pkl)
            self.stacker = safe_pickle_load(stacker_pkl)
            self._has_universal = True

        # Family-specific models
        self.family_models: Dict[int, dict] = {}
        self.model_dir = Path(model_dir) if model_dir else None

        if self.model_dir and self.model_dir.is_dir():
            for family_id in range(DERIV_FAMILY_COUNT):
                loaded = self._load_family_models(family_id)
                if loaded:
                    self.family_models[family_id] = loaded

        # Batch 103: Asset-class-specific models (non-Deriv)
        self.asset_class_models: Dict[int, dict] = {}
        if self.model_dir and self.model_dir.is_dir():
            for ac_id in range(4):  # 0=Forex, 1=Metals, 2=Indices, 3=Energies
                loaded = self._load_asset_class_models(ac_id)
                if loaded:
                    self.asset_class_models[ac_id] = loaded

        # ZMQ setup
        self.context = zmq.Context()
        self.socket = self.context.socket(zmq.REP)
        self.socket.setsockopt(zmq.SNDHWM, 10)
        self.socket.setsockopt(zmq.RCVHWM, 10)
        self.socket.bind(f"tcp://127.0.0.1:{zmq_port}")
        self.zmq_port = zmq_port
        self.heartbeat_timeout = heartbeat_timeout
        self.auth_token = os.environ.get("ZMQ_AUTH_TOKEN", "")
        self.last_heartbeat = datetime.now(timezone.utc)

        self.doubleadapt = DoubleAdaptBridge()
        self.rl_policy = RegimeAwarePolicy()

        # Metrics tracking
        self._start_time = time.time()
        self._request_count = 0
        self._request_ok_count = 0
        self._request_error_count = 0

        # HTTP server setup
        self.enable_http = enable_http and HAS_HTTP
        self.http_port = http_port
        self.http_thread = None
        self.app = None
        if self.enable_http:
            self._setup_http_server()

        print(f"Signal server initialized:")
        print(f"  ZMQ endpoint: tcp://127.0.0.1:{self.zmq_port}")
        if self.enable_http:
            print(f"  HTTP endpoint: http://127.0.0.1:{self.http_port}")
        if self._has_universal:
            print(f"  Universal model: loaded")
        if self.family_models:
            print(f"  Family models: {len(self.family_models)} families loaded")
            for fid, models in self.family_models.items():
                print(f"    Family {fid} ({FAMILY_NAMES[fid]}): {list(models.keys())}")
        if self.asset_class_models:
            print(f"  Asset class models: {len(self.asset_class_models)} classes loaded")
            for ac_id, models in self.asset_class_models.items():
                print(f"    Asset class {ac_id} ({ASSET_CLASS_NAMES[ac_id]}): {list(models.keys())}")
        print(f"  Heartbeat timeout: {self.heartbeat_timeout}s")

    def _load_family_models(self, family_id: int) -> dict:
        """Load ONNX + GBDT models for a specific Deriv family."""
        if not self.model_dir:
            return {}
        prefix = FAMILY_PREFIXES[family_id]
        models: dict = {}

        onnx_path = self.model_dir / f"{prefix}_patchtst.onnx"
        if onnx_path.exists():
            models["onnx"] = ort.InferenceSession(str(onnx_path))
            models["onnx_input"] = models["onnx"].get_inputs()[0].name

        for gbdt_type in ["catboost", "xgboost", "lgbm"]:
            gbdt_path = self.model_dir / f"{prefix}_{gbdt_type}.pkl"
            if gbdt_path.exists():
                models[gbdt_type] = safe_pickle_load(gbdt_path)

        stacker_path = self.model_dir / f"{prefix}_stacker.pkl"
        if stacker_path.exists():
            models["stacker"] = safe_pickle_load(stacker_path)

        return models

    def _load_asset_class_models(self, asset_class: int) -> dict:
        """Load models for a non-Deriv asset class (forex, metals, indices, energies)."""
        if not self.model_dir:
            return {}
        family_name = ASSET_CLASS_NAMES.get(asset_class, "universal")
        models: dict = {}

        onnx_path = self.model_dir / family_name / "model.onnx"
        if onnx_path.exists():
            models["onnx"] = ort.InferenceSession(str(onnx_path))
            models["onnx_input"] = models["onnx"].get_inputs()[0].name

        for gbdt_type in ["catboost", "xgboost", "lgbm"]:
            gbdt_path = self.model_dir / family_name / f"{gbdt_type}.pkl"
            if gbdt_path.exists():
                models[gbdt_type] = safe_pickle_load(gbdt_path)

        stacker_path = self.model_dir / family_name / "stacker.pkl"
        if stacker_path.exists():
            models["stacker"] = safe_pickle_load(stacker_path)

        return models

    def _is_healthy(self) -> bool:
        elapsed = (datetime.now(timezone.utc) - self.last_heartbeat).total_seconds()
        return elapsed <= self.heartbeat_timeout

    @staticmethod
    def _detect_family_from_symbol(symbol: str) -> int:
        """Extract family ID from symbol name (sent by MQL5)."""
        sym_upper = symbol.upper()
        # Sort by key length descending so longer matches take priority
        for key, fid in sorted(FAMILY_IDS.items(), key=lambda x: -len(x[0])):
            if key in sym_upper:
                return fid
        return -1

    def _setup_http_server(self):
        self.app = FastAPI(title="Python Bridge Server", version="1.1.0")
        max_body_bytes = 1_000_000

        def authorized(request: Request) -> bool:
            if not self.auth_token:
                return True
            supplied = request.headers.get("Authorization", "")
            if supplied.startswith("Bearer "):
                supplied = supplied[7:]
            elif "X-API-Key" in request.headers:
                supplied = request.headers["X-API-Key"]
            return hmac.compare_digest(supplied, self.auth_token)

        async def read_json(request: Request):
            body = bytearray()
            async for chunk in request.stream():
                body.extend(chunk)
                if len(body) > max_body_bytes:
                    raise HTTPException(status_code=413, detail="Request body too large")
            try:
                return json.loads(body)
            except (json.JSONDecodeError, UnicodeDecodeError) as exc:
                raise HTTPException(status_code=422, detail="Invalid JSON body") from exc

        @self.app.post("/predict")
        async def predict_endpoint(request: Request):
            self._request_count += 1
            try:
                if not authorized(request):
                    raise HTTPException(status_code=401, detail="Unauthorized")
                data = await read_json(request)
                if not isinstance(data, dict) or "features" not in data:
                    raise HTTPException(status_code=422, detail="Expected an object with features")
                if not isinstance(data["features"], list) or not data["features"]:
                    raise HTTPException(status_code=422, detail="features must be a non-empty numeric list")
                try:
                    features = np.asarray(data["features"], dtype=np.float32)
                except (TypeError, ValueError) as exc:
                    raise HTTPException(status_code=422, detail="features must be numeric") from exc
                if features.ndim != 1 or not np.isfinite(features).all():
                    raise HTTPException(status_code=422, detail="features must be a finite flat vector")
                mode = data.get("mode", "ensemble")
                family_id = data.get("family_id", -1)
                symbol = data.get("symbol", "")
                asset_class = data.get("asset_class", -1)
                if not isinstance(mode, str) or not isinstance(symbol, str):
                    raise HTTPException(status_code=422, detail="Invalid mode or symbol")
                if any(not isinstance(value, int) or isinstance(value, bool)
                       for value in (family_id, asset_class)):
                    raise HTTPException(status_code=422, detail="family_id and asset_class must be integers")
                result = self._process_request(
                    features, mode, family_id=family_id, symbol=symbol, asset_class=asset_class
                )
                if not isinstance(result, dict) or "error" in result:
                    self._request_error_count += 1
                    return JSONResponse(content=result if isinstance(result, dict) else {"error": "Invalid inference result"}, status_code=502)
                self._request_ok_count += 1
                return JSONResponse(content=result)
            except HTTPException as exc:
                self._request_error_count += 1
                raise exc
            except Exception:
                self._request_error_count += 1
                raise HTTPException(status_code=500, detail="Inference request failed")

        @self.app.get("/health")
        async def health_check():
            return JSONResponse(content={
                "status": "healthy",
                "ts": datetime.now(timezone.utc).isoformat(),
                "last_heartbeat": self.last_heartbeat.isoformat(),
                "families_loaded": len(self.family_models),
                "asset_classes_loaded": len(self.asset_class_models),
                "universal_loaded": self._has_universal,
            })

        @self.app.get("/heartbeat")
        async def heartbeat(request: Request):
            if not authorized(request):
                raise HTTPException(status_code=401, detail="Unauthorized")
            self.last_heartbeat = datetime.now(timezone.utc)
            return JSONResponse(content={
                "status": "ok",
                "ts": self.last_heartbeat.isoformat()
            })

        @self.app.get("/version")
        async def version():
            return JSONResponse(content={
                "version": "1.1.0",
                "major": 1,
                "minor": 1,
                "patch": 0,
                "ts": datetime.now(timezone.utc).isoformat()
            })

        @self.app.get("/families")
        async def list_families():
            families = {}
            for fid in range(DERIV_FAMILY_COUNT):
                models = self.family_models.get(fid, {})
                families[str(fid)] = {
                    "name": FAMILY_NAMES[fid],
                    "prefix": FAMILY_PREFIXES[fid],
                    "models_loaded": list(models.keys()),
                    "feature_count": get_feature_count(fid),
                }
            return JSONResponse(content={
                "families": families,
                "universal_loaded": self._has_universal,
                "ts": datetime.now(timezone.utc).isoformat(),
            })

        @self.app.get("/family/{family_id}")
        async def family_status(family_id: int):
            if not 0 <= family_id < DERIV_FAMILY_COUNT:
                raise HTTPException(status_code=404, detail=f"Family ID {family_id} not found")
            models = self.family_models.get(family_id, {})
            return JSONResponse(content={
                "family_id": family_id,
                "name": FAMILY_NAMES[family_id],
                "prefix": FAMILY_PREFIXES[family_id],
                "models_loaded": list(models.keys()),
                "feature_count": get_feature_count(family_id),
                "ts": datetime.now(timezone.utc).isoformat(),
            })

        @self.app.get("/metrics")
        async def metrics():
            return JSONResponse(content={
                "status": "healthy" if self._is_healthy() else "degraded",
                "uptime_seconds": int(time.time() - self._start_time),
                "requests_total": self._request_count,
                "requests_ok": self._request_ok_count,
                "requests_error": self._request_error_count,
                "last_heartbeat_age": int(time.time() - self.last_heartbeat.timestamp()) if self.last_heartbeat else None,
                "zmq_port": self.zmq_port,
                "http_port": self.http_port if self.enable_http else None,
                "models_loaded": len(self.asset_class_models),
            })

    def _process_request(self, features_flat: np.ndarray, mode: str = "ensemble",
                         family_id: int = -1, symbol: str = "", asset_class: int = -1) -> dict:
        try:
            # Batch 103: Route by asset class for non-Deriv instruments
            if 0 <= asset_class <= 3 and asset_class in self.asset_class_models:
                return self._predict_asset_class(features_flat, asset_class, mode)

            # Family detection from symbol if family_id not provided
            if family_id == -1 and symbol:
                family_id = self._detect_family_from_symbol(symbol)

            # Route to family-specific model if available
            if family_id >= 0 and family_id in self.family_models:
                return self._predict_family(features_flat, family_id, mode)

            # Fallback to universal model
            if mode == "doubleadapt":
                return self.predict_doubleadapt(features_flat)
            elif mode == "maml_ppo":
                return self.predict_maml_ppo(features_flat)
            else:
                return self.predict(features_flat)
        except Exception as exc:
            return {"error": str(exc), "ts": datetime.now(timezone.utc).isoformat()}

    def predict(self, features_flat: np.ndarray) -> dict:
        seq, feat = 60, BASE_FEATURE_COUNT
        X_seq = features_flat.reshape(1, seq, feat).astype(np.float32)
        X_flat = features_flat.reshape(1, -1).astype(np.float32)
        logits = self.sess.run(None, {self.input_name: X_seq})[0]
        exp = np.exp(logits - logits.max(axis=1, keepdims=True))
        onnx_probs = exp / exp.sum(axis=1, keepdims=True)
        lgbm_probs = self.lgbm.predict(X_flat)
        meta = self.stacker["scaler"].transform(np.hstack([onnx_probs, lgbm_probs]))
        stack_signal = float(self.stacker["ridge"].predict(meta)[0])
        return {
            "buy_prob": float(onnx_probs[0, 2]),
            "sell_prob": float(onnx_probs[0, 0]),
            "hold_prob": float(onnx_probs[0, 1]),
            "lgbm_buy": float(lgbm_probs[0, 2]),
            "lgbm_sell": float(lgbm_probs[0, 0]),
            "stacker_signal": stack_signal,
            "ts": datetime.now(timezone.utc).isoformat(),
        }

    def _predict_family(self, features_flat: np.ndarray, family_id: int, mode: str) -> dict:
        """Family-specific prediction with Deriv feature expansion."""
        models = self.family_models[family_id]

        # Determine sequence length and feature count for this family
        seq_len = 120 if family_id in (3, 4) else 60  # Jump/DEX use 120
        feat_count = get_feature_count(family_id)  # 83 for Deriv families
        if features_flat.size != seq_len * feat_count:
            return {
                "error": f"Expected {seq_len * feat_count} features for family {family_id}, got {features_flat.size}",
                "ts": datetime.now(timezone.utc).isoformat(),
            }

        result: dict = {
            "family_id": family_id,
            "family_name": FAMILY_NAMES[family_id],
            "ts": datetime.now(timezone.utc).isoformat(),
        }

        # ONNX predictions if available
        if "onnx" in models:
            X_seq = features_flat.reshape(1, seq_len, feat_count).astype(np.float32)
            logits = models["onnx"].run(None, {models["onnx_input"]: X_seq})[0]
            exp = np.exp(logits - logits.max(axis=1, keepdims=True))
            onnx_probs = exp / exp.sum(axis=1, keepdims=True)
            result["onnx_buy"] = float(onnx_probs[0, 2])
            result["onnx_sell"] = float(onnx_probs[0, 0])
            result["onnx_hold"] = float(onnx_probs[0, 1])
            # Also set top-level buy/sell/hold from ONNX
            result["buy_prob"] = float(onnx_probs[0, 2])
            result["sell_prob"] = float(onnx_probs[0, 0])
            result["hold_prob"] = float(onnx_probs[0, 1])

        # GBDT predictions if available
        X_flat = features_flat.reshape(1, -1).astype(np.float32)
        for gbdt_name in ["catboost", "xgboost", "lgbm"]:
            if gbdt_name in models:
                try:
                    probs = models[gbdt_name].predict_proba(X_flat)
                    result[f"{gbdt_name}_buy"] = float(probs[0, 2])
                    result[f"{gbdt_name}_sell"] = float(probs[0, 0])
                except Exception:
                    # Fallback: try predict() for LightGBM which returns probabilities directly
                    probs = models[gbdt_name].predict(X_flat)
                    if probs.ndim == 1:
                        result[f"{gbdt_name}_buy"] = float(probs[0])
                        result[f"{gbdt_name}_sell"] = 1.0 - float(probs[0])
                    else:
                        result[f"{gbdt_name}_buy"] = float(probs[0, 2])
                        result[f"{gbdt_name}_sell"] = float(probs[0, 0])

        # Family-specific stacking if available
        if "stacker" in models:
            signal, error = self._run_stacker(models["stacker"], result)
            if error:
                result["error"] = error
            else:
                result["stacker_signal"] = signal

        return result

    @staticmethod
    def _run_stacker(stacker: dict, result: dict) -> tuple[float | None, str | None]:
        base_names = ["onnx", "lgbm", "catboost", "xgboost"]
        width = getattr(stacker["scaler"], "n_features_in_", None)
        n_base = int(width // 3) if width else int(stacker.get("n_base_models", 2))
        if width and width % 3 or n_base < 2 or n_base > len(base_names):
            return None, "Stacker feature contract is invalid"
        missing = [f"{name}_{side}" for name in base_names[:n_base]
                   for side in ("sell", "buy") if f"{name}_{side}" not in result]
        if missing:
            return None, f"Stacker base probabilities unavailable: {', '.join(missing)}"
        parts = []
        for name in base_names[:n_base]:
            sell = float(result[f"{name}_sell"])
            buy = float(result[f"{name}_buy"])
            hold = float(result.get(f"{name}_hold", 1.0 - sell - buy))
            if not all(np.isfinite([sell, hold, buy])) or min(sell, hold, buy) < 0.0:
                return None, f"Stacker base probabilities invalid: {name}"
            parts.extend([sell, hold, buy])
        meta = stacker["scaler"].transform(np.asarray([parts], dtype=np.float32))
        return float(stacker["ridge"].predict(meta)[0]), None

    def _predict_asset_class(self, features_flat: np.ndarray, asset_class: int, mode: str) -> dict:
        """Asset-class-specific prediction for non-Deriv instruments (Batch 103)."""
        models = self.asset_class_models[asset_class]
        feat_count = ASSET_CLASS_FEATURE_COUNTS.get(asset_class, 57)
        seq_len = 60  # Standard sequence length for non-Deriv

        result: dict = {
            "asset_class": asset_class,
            "asset_class_name": ASSET_CLASS_NAMES.get(asset_class, "unknown"),
            "ts": datetime.now(timezone.utc).isoformat(),
        }

        # ONNX predictions if available
        if "onnx" in models:
            X_seq = features_flat.reshape(1, seq_len, feat_count).astype(np.float32)
            logits = models["onnx"].run(None, {models["onnx_input"]: X_seq})[0]
            exp = np.exp(logits - logits.max(axis=1, keepdims=True))
            onnx_probs = exp / exp.sum(axis=1, keepdims=True)
            result["onnx_buy"] = float(onnx_probs[0, 2])
            result["onnx_sell"] = float(onnx_probs[0, 0])
            result["buy_prob"] = float(onnx_probs[0, 2])
            result["sell_prob"] = float(onnx_probs[0, 0])
            result["hold_prob"] = float(onnx_probs[0, 1])
            result["onnx_hold"] = float(onnx_probs[0, 1])

        # GBDT predictions
        X_flat = features_flat.reshape(1, -1).astype(np.float32)
        for gbdt_name in ["lgbm", "catboost", "xgboost"]:
            if gbdt_name in models:
                try:
                    probs = models[gbdt_name].predict_proba(X_flat)
                    result[f"{gbdt_name}_buy"] = float(probs[0, 2])
                    result[f"{gbdt_name}_sell"] = float(probs[0, 0])
                except Exception:
                    probs = models[gbdt_name].predict(X_flat)
                    if probs.ndim == 1:
                        result[f"{gbdt_name}_buy"] = float(probs[0])
                        result[f"{gbdt_name}_sell"] = 1.0 - float(probs[0])
                    else:
                        result[f"{gbdt_name}_buy"] = float(probs[0, 2])
                        result[f"{gbdt_name}_sell"] = float(probs[0, 0])

        # Stacking if available
        if "stacker" in models:
            signal, error = self._run_stacker(models["stacker"], result)
            if error:
                result["error"] = error
            else:
                result["stacker_signal"] = signal

        return result

    def predict_doubleadapt(self, features_flat: np.ndarray) -> dict:
        self.doubleadapt.update_distribution(features_flat.reshape(1, -1))
        adapted = self.doubleadapt.adapt(features_flat.reshape(1, -1))
        return {
            "adapted_features": adapted.reshape(-1).tolist(),
            "ts": datetime.now(timezone.utc).isoformat(),
            "mode": "doubleadapt",
        }

    def predict_maml_ppo(self, features_flat: np.ndarray) -> dict:
        result = self.rl_policy.act(features_flat[:5])
        result["ts"] = datetime.now(timezone.utc).isoformat()
        result["mode"] = "maml_ppo"
        return result

    def _run_zmq(self):
        poller = zmq.Poller()
        poller.register(self.socket, zmq.POLLIN)

        print(f"ZMQ server listening on tcp://127.0.0.1:{self.zmq_port}")

        while True:
            # L13: Enforce heartbeat timeout
            elapsed = (datetime.now(timezone.utc) - self.last_heartbeat).total_seconds()
            if elapsed > self.heartbeat_timeout:
                print(f"WARNING: Heartbeat timeout exceeded ({elapsed:.1f}s > {self.heartbeat_timeout}s). Shutting down.")
                self.shutdown()
                break

            try:
                events = dict(poller.poll(timeout=5000))

                if self.socket in events:
                    # L16: Guard recv_json for decode errors
                    try:
                        message = self.socket.recv_json()
                    except json.JSONDecodeError as exc:
                        print(f"ZMQ JSON decode error: {exc}")
                        try:
                            self.socket.send_json({"error": f"Invalid JSON: {exc}"})
                        except:
                            pass
                        continue

                    # Authenticate before heartbeat refresh, validation, or inference.
                    if not isinstance(message, dict):
                        self.socket.send_json({"error": "Expected a JSON object"})
                        continue
                    if self.auth_token and message.get("token") != self.auth_token:
                        self.socket.send_json({"error": "Unauthorized"})
                        continue

                    message_type = message.get("type", "")
                    if message_type == "heartbeat":
                        self.last_heartbeat = datetime.now(timezone.utc)
                        try:
                            self.socket.send_json({
                                "status": "ok",
                                "ts": datetime.now(timezone.utc).isoformat()
                            })
                        except Exception:
                            pass
                        continue

                    if "features" not in message:
                        self.socket.send_json({"error": "Missing required key: 'features'"})
                        continue

                    self.last_heartbeat = datetime.now(timezone.utc)

                    try:
                        payload = np.asarray(message["features"], dtype=np.float32)
                    except (TypeError, ValueError):
                        self.socket.send_json({"error": "features must be a numeric flat vector"})
                        continue
                    if payload.ndim != 1 or payload.size == 0 or not np.isfinite(payload).all():
                        self.socket.send_json({"error": "features must be a finite non-empty flat vector"})
                        continue
                    mode = message.get("mode", "ensemble")
                    family_id = message.get("family_id", -1)
                    symbol = message.get("symbol", "")
                    asset_class = message.get("asset_class", -1)
                    self._request_count += 1
                    result = self._process_request(payload, mode, family_id=family_id, symbol=symbol, asset_class=asset_class)
                    if "error" in result:
                        self._request_error_count += 1
                    else:
                        self._request_ok_count += 1
                    self.socket.send_json(result)

            except KeyboardInterrupt:
                print("\nZMQ server shutting down...")
                break
            except Exception as exc:
                print(f"ZMQ error: {exc}")
                try:
                    self.socket.send_json({"error": str(exc)})
                except:
                    pass

    def _run_http(self):
        if self.app and HAS_HTTP:
            print(f"HTTP server listening on http://127.0.0.1:{self.http_port}")
            uvicorn.run(
                self.app,
                host="127.0.0.1",
                port=self.http_port,
                log_level="info",
                limit_concurrency=10
            )

    def run(self) -> None:
        if self.enable_http:
            self.http_thread = threading.Thread(target=self._run_http, daemon=True)
            self.http_thread.start()
        self._run_zmq()

    # L17: Callers should call shutdown() on exit to close socket and context cleanly.
    def shutdown(self):
        print("Shutting down server...")
        try:
            self.socket.close()
        except:
            pass
        try:
            self.context.term()
        except:
            pass


def main() -> None:
    parser = argparse.ArgumentParser(description="Serve ensemble predictions over ZeroMQ and/or HTTP.")
    # Universal model args (backward compatible)
    parser.add_argument("--patchtst-onnx", default="")
    parser.add_argument("--lgbm-pkl", default="")
    parser.add_argument("--stacker-pkl", default="")
    # Family-aware model directory
    parser.add_argument("--model-dir", default="",
                        help="Directory containing family-specific models ({prefix}_*.onnx/pkl)")
    parser.add_argument("--zmq-port", type=int, default=5555)
    parser.add_argument("--http-port", type=int, default=8000)
    parser.add_argument("--disable-http", action="store_true")
    parser.add_argument("--heartbeat-timeout", type=int, default=30)
    args = parser.parse_args()

    if not args.model_dir and not (args.patchtst_onnx and args.lgbm_pkl and args.stacker_pkl):
        parser.error("Either --model-dir or all of --patchtst-onnx, --lgbm-pkl, --stacker-pkl are required")

    server = SignalServer(
        patchtst_onnx=args.patchtst_onnx,
        lgbm_pkl=args.lgbm_pkl,
        stacker_pkl=args.stacker_pkl,
        model_dir=args.model_dir,
        zmq_port=args.zmq_port,
        http_port=args.http_port,
        enable_http=not args.disable_http,
        heartbeat_timeout=args.heartbeat_timeout
    )

    try:
        server.run()
    except KeyboardInterrupt:
        print("\nReceived shutdown signal")
    finally:
        server.shutdown()


if __name__ == "__main__":
    main()
