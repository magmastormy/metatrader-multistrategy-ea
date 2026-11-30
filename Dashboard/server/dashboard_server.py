"""EA Command Center Dashboard Server — FastAPI + WebSocket."""

import base64
import binascii
import asyncio
import hmac
import json
import logging
from contextlib import asynccontextmanager, suppress
from typing import Optional
from urllib.parse import urlsplit

from fastapi import FastAPI, HTTPException, Query, Request, WebSocket, WebSocketDisconnect
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse

from .config import (
    API_TOKEN,
    CORS_ORIGINS,
    MAX_STATE_BODY_BYTES,
    SERVER_HOST,
    SERVER_PORT,
    WS_SEND_TIMEOUT_SECONDS,
)
from .log_tailer import MT5LogTailer
from .state_manager import StateManager, validate_state

logger = logging.getLogger("dashboard")

state_manager = StateManager()
_ws_clients: set[WebSocket] = set()
_ws_lock = asyncio.Lock()
_broadcast_lock = asyncio.Lock()


@asynccontextmanager
async def lifespan(app: FastAPI):
    tailer = MT5LogTailer(callback=on_log_entry)
    tailer_task = asyncio.create_task(tailer.start(), name="mt5-log-tailer")
    try:
        yield
    finally:
        await tailer.stop()
        tailer_task.cancel()
        with suppress(asyncio.CancelledError):
            await tailer_task


app = FastAPI(title="EA Command Center", version="1.0.0", lifespan=lifespan)
app.add_middleware(
    CORSMiddleware,
    allow_origins=CORS_ORIGINS,
    allow_credentials=False,
    allow_methods=["*"],
    allow_headers=["*"],
)


def _is_allowed_origin(origin: Optional[str]) -> bool:
    if origin is None:
        return True
    normalized_origin = origin.rstrip("/")
    return any(normalized_origin == allowed.rstrip("/") for allowed in CORS_ORIGINS)


def _is_allowed_host(host: Optional[str]) -> bool:
    if not host:
        return False
    try:
        hostname = urlsplit("//" + host).hostname
    except ValueError:
        return False
    return hostname in {"localhost", "127.0.0.1", "::1"}


def _is_authorized(headers) -> bool:
    if not API_TOKEN:
        return True
    authorization = headers.get("Authorization", "")
    supplied = authorization[7:] if authorization.startswith("Bearer ") else headers.get("X-API-Key", "")
    return bool(supplied) and hmac.compare_digest(supplied, API_TOKEN)


def _websocket_protocol(headers) -> Optional[str]:
    protocols = [item.strip() for item in headers.get("Sec-WebSocket-Protocol", "").split(",")]
    if "dashboard" not in protocols:
        return None
    if not API_TOKEN or _is_authorized(headers):
        return "dashboard"
    for protocol in protocols:
        if not protocol.startswith("token."):
            continue
        encoded = protocol[6:]
        try:
            supplied = base64.urlsafe_b64decode(encoded + "=" * (-len(encoded) % 4)).decode("utf-8")
        except (ValueError, UnicodeDecodeError, binascii.Error):
            continue
        if hmac.compare_digest(supplied, API_TOKEN):
            return "dashboard"
    return None


async def _send_text(ws: WebSocket, payload: str) -> None:
    await asyncio.wait_for(ws.send_text(payload), timeout=WS_SEND_TIMEOUT_SECONDS)


async def _close_socket(ws: WebSocket, code: int = 1011) -> None:
    try:
        await asyncio.wait_for(ws.close(code=code), timeout=WS_SEND_TIMEOUT_SECONDS)
    except Exception:
        pass


@app.middleware("http")
async def security_middleware(request: Request, call_next):
    if not _is_allowed_host(request.headers.get("Host")):
        return JSONResponse(status_code=403, content={"detail": "Host not allowed"})
    origin = request.headers.get("Origin")
    if origin is not None and not _is_allowed_origin(origin):
        return JSONResponse(status_code=403, content={"detail": "Origin not allowed"})
    if request.method != "OPTIONS" and request.url.path != "/health" and not _is_authorized(request.headers):
        return JSONResponse(
            status_code=401,
            content={"detail": "Unauthorized"},
            headers={"WWW-Authenticate": "Bearer"},
        )
    return await call_next(request)


async def _broadcast(message: dict) -> None:
    payload = json.dumps(message, allow_nan=False)
    async with _broadcast_lock:
        async with _ws_lock:
            clients = tuple(_ws_clients)
        results = await asyncio.gather(
            *(_send_text(ws, payload) for ws in clients),
            return_exceptions=True,
        )
        dead = [ws for ws, result in zip(clients, results) if isinstance(result, BaseException)]
        if dead:
            async with _ws_lock:
                for ws in dead:
                    _ws_clients.discard(ws)
            await asyncio.gather(*(_close_socket(ws) for ws in dead), return_exceptions=True)


async def _read_limited_body(request: Request) -> bytes:
    body = bytearray()
    async for chunk in request.stream():
        body.extend(chunk)
        if len(body) > MAX_STATE_BODY_BYTES:
            raise HTTPException(status_code=413, detail="Request body too large")
    return bytes(body)


@app.post("/state")
async def receive_state(request: Request):
    raw = await _read_limited_body(request)
    if not raw:
        raise HTTPException(status_code=422, detail="Empty body")
    try:
        body = json.loads(raw)
        validate_state(body)
    except (ValueError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        logger.warning("Invalid state push: %s", exc)
        raise HTTPException(status_code=422, detail="Invalid state payload") from exc
    stored = await state_manager.update_state(body)
    await _broadcast({"type": "state", "data": stored})
    return {"status": "ok"}


@app.get("/health")
async def health():
    return {"status": "healthy"}


@app.get("/api/status")
async def get_status():
    return await state_manager.get_state()


@app.get("/api/positions")
async def get_positions():
    return await state_manager.get_positions()


@app.get("/api/risk")
async def get_risk():
    return await state_manager.get_risk()


@app.get("/api/performance")
async def get_performance():
    return await state_manager.get_performance()


@app.get("/api/consensus/{symbol}")
async def get_consensus(symbol: str):
    return await state_manager.get_consensus(symbol)


@app.get("/api/ai")
async def get_ai():
    return await state_manager.get_ai()


@app.get("/api/strategies")
async def get_strategies():
    return await state_manager.get_strategies()


@app.get("/api/equity-history")
async def get_equity_history():
    return await state_manager.get_equity_history()


@app.get("/api/risk-history")
async def get_risk_history():
    return await state_manager.get_risk_history()


@app.get("/api/logs")
async def get_logs(
    limit: int = Query(default=100),
    tag: Optional[str] = Query(default=None, max_length=128),
):
    return await state_manager.get_logs(limit=limit, tag=tag)


@app.get("/api/alerts")
async def get_alerts(limit: int = Query(default=50)):
    return await state_manager.get_alerts(limit=limit)


@app.websocket("/ws")
async def websocket_endpoint(ws: WebSocket):
    origin = ws.headers.get("origin")
    if origin is None or not _is_allowed_origin(origin) or not _is_allowed_host(ws.headers.get("host")):
        await ws.close(code=1008)
        return
    protocol = _websocket_protocol(ws.headers)
    if protocol is None:
        await ws.close(code=1008)
        return

    await ws.accept(subprotocol=protocol)
    async with _ws_lock:
        _ws_clients.add(ws)
    try:
        current = await state_manager.get_state()
        await _send_text(ws, json.dumps({"type": "state", "data": current}, allow_nan=False))
        while True:
            await ws.receive_text()
            await _send_text(ws, json.dumps({
                "type": "error",
                "data": {"message": "The dashboard is read-only; trading commands are not supported."},
            }))
    except (WebSocketDisconnect, asyncio.TimeoutError):
        pass
    except Exception:
        logger.exception("WebSocket handler failed")
    finally:
        async with _ws_lock:
            _ws_clients.discard(ws)
        await _close_socket(ws, code=1000)


async def on_log_entry(entry: dict) -> None:
    await state_manager.add_log(entry)
    await _broadcast({"type": "log", "data": entry})
    tag = entry.get("tag", "")
    if tag in ("SPIKE-ALARM", "EMERGENCY"):
        message = entry.get("raw", "")
        await state_manager.add_alert("error", message)
        await _broadcast({"type": "alert", "data": {"severity": "error", "message": message}})
    elif tag == "SIGNAL-REJECTED":
        await state_manager.add_alert("info", entry.get("raw", ""))


def main() -> None:
    import uvicorn

    uvicorn.run(app, host=SERVER_HOST, port=SERVER_PORT, reload=False, log_level="info")


if __name__ == "__main__":
    main()
