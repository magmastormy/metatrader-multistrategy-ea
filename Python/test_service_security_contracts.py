from __future__ import annotations

import contextlib
import asyncio
import importlib.util
import io
import json
import os
import pickle
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import Mock, patch

import numpy as np
from fastapi.testclient import TestClient

ROOT = Path(__file__).resolve().parents[1]
PYTHON_DIR = ROOT / "Python"
TOOLS_DIR = ROOT / "Tools" / "walkforward"
for directory in (ROOT, PYTHON_DIR, TOOLS_DIR):
    if str(directory) not in sys.path:
        sys.path.insert(0, str(directory))

import safe_pickle
import zmq_server
from Dashboard.server import dashboard_server
from Dashboard.server.config import LOG_BUFFER_SIZE
from Dashboard.server.log_tailer import MT5LogTailer
from Dashboard.server.state_manager import StateManager
from dataio import load_ohlc_signals
from run_wfo import run_single_symbol
from walkforward import make_windows


class _ExecPayload:
    def __init__(self, expression: str) -> None:
        self.expression = expression

    def __reduce__(self):
        return eval, (self.expression,)


def _load_export_module():
    spec = importlib.util.spec_from_file_location(
        "nn_vol_model_export", ROOT / "Tools" / "nn_vol_model_export.py"
    )
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


def _bare_signal_server(token: str = "") -> zmq_server.SignalServer:
    server = zmq_server.SignalServer.__new__(zmq_server.SignalServer)
    server.auth_token = token
    server.last_heartbeat = datetime.now(timezone.utc)
    server.heartbeat_timeout = 3600
    server._request_count = 0
    server._request_ok_count = 0
    server._request_error_count = 0
    server.family_models = {}
    server.asset_class_models = {}
    server._has_universal = False
    server._start_time = 0.0
    server.zmq_port = 5555
    server.http_port = 8000
    server.enable_http = True
    server._process_request = Mock(return_value={"buy_prob": 0.7})
    server._setup_http_server()
    return server


class _FakeSocket:
    def __init__(self, message: dict) -> None:
        self.message = message
        self.sent = []

    def recv_json(self):
        return self.message

    def send_json(self, payload: dict) -> None:
        self.sent.append(payload)


class _OneMessagePoller:
    def __init__(self, socket: _FakeSocket) -> None:
        self.socket = socket
        self.polls = 0

    def register(self, socket, flags) -> None:
        pass

    def poll(self, timeout):
        self.polls += 1
        if self.polls > 1:
            raise KeyboardInterrupt
        return {self.socket: zmq_server.zmq.POLLIN}


class SafePickleTests(unittest.TestCase):
    def test_eval_payload_is_blocked_without_execution(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            marker = Path(directory) / "executed"
            artifact = Path(directory) / "model.pkl"
            expression = f"__import__('pathlib').Path({str(marker)!r}).write_text('executed')"
            with artifact.open("wb") as handle:
                pickle.dump(_ExecPayload(expression), handle)

            with self.assertRaises(pickle.UnpicklingError):
                safe_pickle.safe_pickle_load(str(artifact))
            self.assertFalse(marker.exists())

    def test_supported_numpy_and_stacker_models_round_trip(self) -> None:
        from sklearn.linear_model import Ridge
        from sklearn.preprocessing import StandardScaler

        scaler = StandardScaler().fit(np.array([[0.0, 2.0], [2.0, 4.0]]))
        ridge = Ridge().fit(np.array([[0.0, 2.0], [2.0, 4.0]]), np.array([0.0, 1.0]))
        bundle = {"scaler": scaler, "ridge": ridge, "weights": np.array([0.25, 0.75])}
        with tempfile.TemporaryDirectory() as directory:
            artifact = Path(directory) / "stacker.pkl"
            with artifact.open("wb") as handle:
                pickle.dump(bundle, handle)
            loaded = safe_pickle.safe_pickle_load(str(artifact))

        np.testing.assert_allclose(loaded["weights"], [0.25, 0.75])
        np.testing.assert_allclose(loaded["scaler"].transform([[1.0, 3.0]]), [[0.0, 0.0]])
        self.assertAlmostEqual(float(loaded["ridge"].predict([[1.0, 3.0]])[0]), 0.5)

    def test_numpy_protocol_four_noncontiguous_array_round_trips(self) -> None:
        values = np.arange(24.0).reshape(4, 6)[:, ::2]
        self.assertFalse(values.flags.c_contiguous)
        with tempfile.TemporaryDirectory() as directory:
            artifact = Path(directory) / 'array.pkl'
            with artifact.open('wb') as handle:
                pickle.dump(values, handle, protocol=4)
            loaded = safe_pickle.safe_pickle_load(str(artifact))
        np.testing.assert_array_equal(loaded, values)

    def test_supported_lightgbm_model_round_trips(self) -> None:
        from lightgbm import LGBMClassifier

        model = LGBMClassifier(n_estimators=3, max_depth=2, verbosity=-1).fit(
            np.array([[0.0], [1.0], [2.0], [3.0]]), np.array([0, 0, 1, 1])
        )
        with tempfile.TemporaryDirectory() as directory:
            artifact = Path(directory) / "model.pkl"
            with artifact.open("wb") as handle:
                pickle.dump(model, handle)
            loaded = safe_pickle.safe_pickle_load(str(artifact))
        np.testing.assert_allclose(
            loaded.booster_.predict(np.array([[1.5]])),
            model.booster_.predict(np.array([[1.5]])),
        )


class SignalServerSecurityTests(unittest.TestCase):
    def test_unauthorized_zmq_heartbeat_cannot_refresh_liveness(self) -> None:
        server = _bare_signal_server(token="secret")
        server.last_heartbeat = datetime.now(timezone.utc) - timedelta(minutes=5)
        previous = server.last_heartbeat
        socket = _FakeSocket({"type": "heartbeat"})
        poller = _OneMessagePoller(socket)
        server.socket = socket
        with patch.object(zmq_server.zmq, "Poller", return_value=poller), contextlib.redirect_stdout(io.StringIO()):
            server._run_zmq()

        self.assertEqual(socket.sent, [{"error": "Unauthorized"}])
        self.assertEqual(server.last_heartbeat, previous)

    def test_authorized_zmq_heartbeat_refreshes_liveness(self) -> None:
        server = _bare_signal_server(token="secret")
        server.last_heartbeat = datetime.now(timezone.utc) - timedelta(minutes=5)
        previous = server.last_heartbeat
        socket = _FakeSocket({"type": "heartbeat", "token": "secret"})
        poller = _OneMessagePoller(socket)
        server.socket = socket
        with patch.object(zmq_server.zmq, "Poller", return_value=poller), contextlib.redirect_stdout(io.StringIO()):
            server._run_zmq()

        self.assertEqual(socket.sent[0]["status"], "ok")
        self.assertGreater(server.last_heartbeat, previous)

    def test_http_inference_error_is_not_counted_as_success(self) -> None:
        server = _bare_signal_server()
        server._process_request.return_value = {"error": "model unavailable"}
        with TestClient(server.app) as client:
            response = client.post("/predict", json={"features": [0.0]})

        self.assertEqual(response.status_code, 502)
        self.assertEqual(server._request_count, 1)
        self.assertEqual(server._request_ok_count, 0)
        self.assertEqual(server._request_error_count, 1)

    def test_http_predict_requires_configured_token(self) -> None:
        server = _bare_signal_server(token="secret")
        with TestClient(server.app) as client:
            response = client.post("/predict", json={"features": [0.0]})
            allowed = client.post(
                "/predict", json={"features": [0.0]}, headers={"Authorization": "Bearer secret"}
            )

        self.assertEqual(response.status_code, 401)
        self.assertEqual(allowed.status_code, 200)
        server._process_request.assert_called_once()

    def test_http_predict_rejects_non_object_payload(self) -> None:
        server = _bare_signal_server()
        with TestClient(server.app) as client:
            response = client.post("/predict", json=[0.0, 1.0])
        self.assertEqual(response.status_code, 422)
        server._process_request.assert_not_called()

    def test_http_predict_rejects_non_finite_features(self) -> None:
        server = _bare_signal_server()
        with TestClient(server.app) as client:
            response = client.post(
                "/predict",
                content=b'{"features":[NaN]}',
                headers={"Content-Type": "application/json"},
            )
        self.assertEqual(response.status_code, 422)
        server._process_request.assert_not_called()

    def test_http_predict_rejects_oversized_body_before_dispatch(self) -> None:
        server = _bare_signal_server()
        with TestClient(server.app) as client:
            response = client.post(
                "/predict",
                content=b" " * 1_000_001,
                headers={"Content-Type": "application/json"},
            )
        self.assertEqual(response.status_code, 413)
        server._process_request.assert_not_called()

    def test_enabled_http_transport_fails_startup_without_dependencies(self) -> None:
        fake_context = Mock()
        with patch.object(zmq_server, "HAS_HTTP", False), patch.object(
            zmq_server.zmq, "Context", return_value=fake_context
        ), contextlib.redirect_stdout(io.StringIO()):
            with self.assertRaises(RuntimeError):
                zmq_server.SignalServer(enable_http=True)


class DashboardSecurityTests(unittest.TestCase):
    def setUp(self) -> None:
        self.manager = StateManager()
        self.original_manager = dashboard_server.state_manager
        self.original_token = dashboard_server.API_TOKEN
        dashboard_server.state_manager = self.manager
        dashboard_server.API_TOKEN = ""
        self.client = TestClient(dashboard_server.app, base_url="http://127.0.0.1:8765")
        self.client.__enter__()

    def tearDown(self) -> None:
        self.client.__exit__(None, None, None)
        dashboard_server.state_manager = self.original_manager
        dashboard_server.API_TOKEN = self.original_token

    def test_state_accepts_ea_without_origin_but_rejects_bad_origin_and_host(self) -> None:
        allowed = self.client.post("/state", json={"account": {"equity": 10.0}})
        self.assertEqual(allowed.status_code, 200)
        bad_origin = self.client.post(
            "/state", json={"account": {"equity": 11.0}}, headers={"Origin": "https://evil.example"}
        )
        self.assertEqual(bad_origin.status_code, 403)
        bad_host = self.client.post(
            "/state", json={"account": {"equity": 12.0}}, headers={"Host": "evil.example"}
        )
        self.assertEqual(bad_host.status_code, 403)

    def test_state_enforces_streamed_body_limit(self) -> None:
        response = self.client.post("/state", content=b" " * 1_000_001)
        self.assertEqual(response.status_code, 413)

    def test_state_rejects_invalid_shapes_and_non_finite_numbers(self) -> None:
        for body in ([], {"account": []}, {"risk": None}, {"positions": {}}, {"account": {"equity": float("nan")}}):
            with self.subTest(body=body):
                response = self.client.post("/state", content=json.dumps(body), headers={"Content-Type": "application/json"})
                self.assertEqual(response.status_code, 422)

    def test_validated_preflight_skips_auth_but_invalid_origin_is_rejected(self) -> None:
        dashboard_server.API_TOKEN = "secret"
        headers = {
            "Host": "127.0.0.1:8765",
            "Origin": "http://localhost:5173",
            "Access-Control-Request-Method": "GET",
            "Access-Control-Request-Headers": "x-api-key",
        }
        allowed = self.client.options("/api/status", headers=headers)
        self.assertEqual(allowed.status_code, 200)
        self.assertEqual(allowed.headers["access-control-allow-origin"], "http://localhost:5173")
        bad_origin = self.client.options(
            "/api/status", headers={**headers, "Origin": "https://evil.example"}
        )
        self.assertEqual(bad_origin.status_code, 403)

    def test_websocket_accepts_browser_subprotocol_token(self) -> None:
        import base64

        dashboard_server.API_TOKEN = "secret"
        encoded = base64.urlsafe_b64encode(b"secret").decode("ascii").rstrip("=")
        headers = {
            "Host": "127.0.0.1:8765",
            "Origin": "http://localhost:5173",
            "Sec-WebSocket-Protocol": f"dashboard, token.{encoded}",
        }
        with self.client.websocket_connect("/ws", headers=headers) as socket:
            self.assertEqual(socket.receive_json()["type"], "state")

    def test_configured_token_protects_reads_writes_and_websocket(self) -> None:
        dashboard_server.API_TOKEN = "secret"
        self.assertEqual(self.client.get("/api/status").status_code, 401)
        self.assertEqual(self.client.post("/state", json={}).status_code, 401)
        headers = {
            "Host": "127.0.0.1:8765",
            "Authorization": "Bearer secret",
            "Sec-WebSocket-Protocol": "dashboard",
        }
        self.assertEqual(self.client.get("/api/status", headers=headers).status_code, 200)
        self.assertEqual(self.client.post("/state", json={}, headers=headers).status_code, 200)
        with self.assertRaises(Exception):
            with self.client.websocket_connect("/ws", headers={"Host": "127.0.0.1:8765", "Origin": "http://localhost:5173"}):
                pass
        with self.client.websocket_connect(
            "/ws", headers={**headers, "Origin": "http://localhost:5173"}
        ) as socket:
            self.assertEqual(socket.receive_json()["type"], "state")

    def test_websocket_requires_an_allowed_origin(self) -> None:
        headers = {"Host": "127.0.0.1:8765"}
        with self.assertRaises(Exception):
            with self.client.websocket_connect("/ws", headers=headers):
                pass
        with self.assertRaises(Exception):
            with self.client.websocket_connect("/ws", headers={**headers, "Origin": "https://evil.example"}):
                pass

    def test_history_limits_are_clamped(self) -> None:
        for limit in (-1, 0, 100_000):
            with self.subTest(limit=limit):
                response = self.client.get(f"/api/logs?limit={limit}")
                self.assertEqual(response.status_code, 200)
                self.assertLessEqual(len(response.json()), LOG_BUFFER_SIZE)

    def test_alert_uses_frontend_severity_contract(self) -> None:
        asyncio.run(dashboard_server.on_log_entry({"tag": "EMERGENCY", "raw": "halt"}))
        alerts = asyncio.run(self.manager.get_alerts())
        self.assertEqual(alerts[-1]["severity"], "error")

    def test_consensus_symbol_entries_must_be_objects(self) -> None:
        for symbols in ([], {"EURUSD": 1}, {"EURUSD": []}):
            with self.subTest(symbols=symbols):
                response = self.client.post("/state", json={"consensus": {"symbols": symbols}})
                self.assertEqual(response.status_code, 422)
        self.assertEqual(self.client.get("/api/consensus/EURUSD").json(), {})

    def test_slow_websocket_cannot_block_other_clients(self) -> None:
        class SlowSocket:
            def __init__(self):
                self.closed = False

            async def send_text(self, payload):
                await asyncio.Event().wait()

            async def close(self, code=1000):
                self.closed = True

        class FastSocket:
            def __init__(self):
                self.messages = []

            async def send_text(self, payload):
                self.messages.append(payload)

        async def exercise():
            slow, fast = SlowSocket(), FastSocket()
            dashboard_server._ws_clients = {slow, fast}
            try:
                await asyncio.wait_for(dashboard_server._broadcast({"type": "state"}), timeout=1.2)
                self.assertEqual(len(fast.messages), 1)
                self.assertNotIn(slow, dashboard_server._ws_clients)
                self.assertTrue(slow.closed)
            finally:
                dashboard_server._ws_clients.clear()

        asyncio.run(exercise())

    def test_direct_launch_passes_app_object(self) -> None:
        import uvicorn

        with patch.object(uvicorn, "run") as run:
            dashboard_server.main()
        self.assertIs(run.call_args.args[0], dashboard_server.app)


class DashboardLogTailerTests(unittest.TestCase):
    def test_utf16_logs_and_truncation_are_read_from_correct_offsets(self) -> None:
        entries = []

        async def callback(entry):
            entries.append(entry)

        async def exercise():
            tailer = MT5LogTailer(callback=callback)
            with tempfile.TemporaryDirectory() as directory:
                path = Path(directory) / "20261126.log"
                path.write_text("first\n[EMERGENCY] halt\n", encoding="utf-16")
                tailer._current_file = str(path)
                tailer._file_offset = 0
                await tailer._read_new_lines(str(path))
                self.assertEqual(len(entries), 1)
                path.write_text("[HEARTBEAT] scans=1\n", encoding="utf-16")
                await tailer._read_new_lines(str(path))
                self.assertEqual(entries[-1]["tag"], "HEARTBEAT")

        asyncio.run(exercise())

    def test_utf16_bom_split_and_incomplete_line_are_not_corrupted(self) -> None:
        entries = []

        async def callback(entry):
            entries.append(entry)

        async def exercise():
            tailer = MT5LogTailer(callback=callback)
            with tempfile.TemporaryDirectory() as directory:
                path = Path(directory) / "20261126.log"
                encoded = "[EMERGENCY] halt\n".encode("utf-16")
                path.write_bytes(encoded[:1])
                tailer._current_file = str(path)
                await tailer._read_new_lines(str(path))
                self.assertEqual(entries, [])
                with path.open("ab") as handle:
                    handle.write(encoded[1:11])
                await tailer._read_new_lines(str(path))
                self.assertEqual(entries, [])
                with path.open("ab") as handle:
                    handle.write(encoded[11:])
                await tailer._read_new_lines(str(path))
                self.assertEqual(entries[-1]["tag"], "EMERGENCY")
                self.assertEqual(entries[-1]["raw"], "[EMERGENCY] halt")

        asyncio.run(exercise())

    def test_bomless_utf16_byte_split_waits_for_encoding_detection(self) -> None:
        entries = []

        async def callback(entry):
            entries.append(entry)

        async def exercise():
            tailer = MT5LogTailer(callback=callback)
            with tempfile.TemporaryDirectory() as directory:
                path = Path(directory) / "20261126.log"
                encoded = "[EMERGENCY] halt\n".encode("utf-16-le")
                path.write_bytes(encoded[:1])
                tailer._current_file = str(path)
                await tailer._read_new_lines(str(path))
                self.assertEqual(entries, [])
                with path.open("ab") as handle:
                    handle.write(encoded[1:])
                await tailer._read_new_lines(str(path))
                self.assertEqual(entries[-1]["tag"], "EMERGENCY")
                self.assertEqual(entries[-1]["raw"], "[EMERGENCY] halt")

        asyncio.run(exercise())

    def test_same_size_rewrite_resets_decoder_and_offset(self) -> None:
        entries = []

        async def callback(entry):
            entries.append(entry)

        async def exercise():
            tailer = MT5LogTailer(callback=callback)
            with tempfile.TemporaryDirectory() as directory:
                path = Path(directory) / "20261126.log"
                first = "[HEARTBEAT] scans=1\n"
                second = "[EMERGENCY] halt!!!\n"
                self.assertEqual(len(first), len(second))
                path.write_text(first, encoding="utf-16")
                tailer._current_file = str(path)
                await tailer._read_new_lines(str(path))
                self.assertEqual(entries[-1]["tag"], "HEARTBEAT")
                path.write_text(second, encoding="utf-16")
                await tailer._read_new_lines(str(path))
                self.assertEqual(entries[-1]["tag"], "EMERGENCY")
                self.assertEqual(entries[-1]["raw"], second.strip())

        asyncio.run(exercise())

    def test_stop_cancels_polling_task(self) -> None:
        async def exercise():
            tailer = MT5LogTailer(log_dir="/path/that/does/not/exist")
            with patch.dict(sys.modules, {"watchfiles": None}):
                task = asyncio.create_task(tailer.start())
                await asyncio.sleep(0)
                await asyncio.wait_for(tailer.stop(), timeout=1.0)
                with contextlib.suppress(asyncio.CancelledError):
                    await asyncio.wait_for(task, timeout=1.0)
                self.assertTrue(task.cancelled())

        asyncio.run(exercise())

    def test_state_snapshots_cannot_mutate_stored_data(self) -> None:
        async def exercise():
            manager = StateManager()
            await manager.update_state({"account": {"equity": 10.0}})
            snapshot = await manager.get_state()
            snapshot["account"]["equity"] = 0.0
            self.assertEqual((await manager.get_state())["account"]["equity"], 10.0)

        asyncio.run(exercise())


class WalkForwardIntegrityTests(unittest.TestCase):
    def _write_csv(self, directory: str, rows: str) -> Path:
        path = Path(directory) / "input.csv"
        path.write_text(
            "time,open,high,low,close,spread,atr,Test_signal,Test_confidence\n" + rows,
            encoding="utf-8",
        )
        return path

    def test_missing_price_is_rejected_instead_of_zero(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            path = self._write_csv(directory, "1,1.0,1.2,0.9,,1,0,0\n")
            with self.assertRaises(ValueError):
                load_ohlc_signals(path)

    def test_non_finite_price_is_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            path = self._write_csv(directory, "1,1.0,inf,0.9,1.0,1,0.1,0,0\n")
            with self.assertRaises(ValueError):
                load_ohlc_signals(path)

    def test_inverted_ohlc_is_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            path = self._write_csv(directory, "1,1.0,0.8,0.9,1.0,1,0.1,0,0\n")
            with self.assertRaises(ValueError):
                load_ohlc_signals(path)

    def test_mismatched_signal_length_is_not_padded(self) -> None:
        data = {
            "opens": [1.0], "highs": [1.1], "lows": [0.9], "closes": [1.0],
            "atr": [0.1], "strategies": {"Test": ([], [])},
        }
        with self.assertRaises(ValueError):
            run_single_symbol("TEST", data, 1.5, 1, 1, 1, 1.5, 2.0, 60)

    def test_non_positive_windows_are_rejected(self) -> None:
        for train, test, step in ((0, 1, None), (1, 0, None), (1, 1, 0), (1, 1, -1)):
            with self.subTest(train=train, test=test, step=step):
                code = (
                    "from walkforward import make_windows; "
                    f"make_windows(10, {train}, {test}, {step!r})"
                )
                try:
                    result = subprocess.run(
                        [sys.executable, "-c", code],
                        cwd=TOOLS_DIR,
                        capture_output=True,
                        text=True,
                        timeout=10,
                    )
                except subprocess.TimeoutExpired:
                    self.fail("invalid window arguments did not fail immediately")
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("ValueError", result.stderr)


class VolatilityExportPathTests(unittest.TestCase):
    def test_symbol_cannot_escape_output_directory(self) -> None:
        module = _load_export_module()
        self.assertTrue(hasattr(module, "artifact_path"), "safe artifact path helper is missing")
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for symbol in ("../escape", "..\\escape", "/tmp/escape", "C:\\escape", ".."):
                with self.subTest(symbol=symbol), self.assertRaises(ValueError):
                    module.artifact_path(root, symbol)
            resolved_root = root.resolve()
            self.assertEqual(module.artifact_path(root, "EURUSD"), resolved_root / "EURUSD_15_vol.csv")
            self.assertEqual(
                module.artifact_path(root, "Volatility 75 Index"),
                resolved_root / "Volatility_75_Index_15_vol.csv",
            )


if __name__ == "__main__":
    unittest.main()
