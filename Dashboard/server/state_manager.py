"""In-memory state manager for the EA dashboard."""

import asyncio
import copy
import math
import time
from collections import deque
from datetime import datetime, timezone
from typing import Any, Optional

from .config import (
    EQUITY_HISTORY_SIZE,
    RISK_HISTORY_SIZE,
    LOG_BUFFER_SIZE,
    ALERT_BUFFER_SIZE,
)


def validate_state(data: Any) -> dict[str, Any]:
    if not isinstance(data, dict):
        raise ValueError("State must be a JSON object")
    for key in ("account", "risk", "performance", "ai", "consensus"):
        if key in data and not isinstance(data[key], dict):
            raise ValueError(f"{key} must be an object")
    for key in ("positions", "strategies"):
        if key in data and not isinstance(data[key], list):
            raise ValueError(f"{key} must be an array")
    if "timestamp" in data and not isinstance(data["timestamp"], (str, int, float)):
        raise ValueError("timestamp must be a string or number")
    consensus = data.get("consensus")
    if consensus is not None:
        symbols = consensus.get("symbols", {})
        if not isinstance(symbols, dict) or any(not isinstance(entry, dict) for entry in symbols.values()):
            raise ValueError("consensus.symbols must contain symbol objects")
    def validate_value(value: Any, depth: int = 0) -> None:
        if depth > 20:
            raise ValueError("State nesting is too deep")
        if isinstance(value, float) and not math.isfinite(value):
            raise ValueError("State numbers must be finite")
        if isinstance(value, dict):
            for key, item in value.items():
                if not isinstance(key, str):
                    raise ValueError("State keys must be strings")
                validate_value(item, depth + 1)
        elif isinstance(value, list):
            for item in value:
                validate_value(item, depth + 1)
        elif value is not None and not isinstance(value, (str, int, float, bool)):
            raise ValueError("State contains an unsupported value")

    validate_value(data)
    return data


class StateManager:
    """Thread-safe in-memory store for EA state with history buffers."""

    def __init__(self) -> None:
        self._lock = asyncio.Lock()
        self._state: dict[str, Any] = {}
        self._last_update: float = 0.0
        self._equity_history: deque[dict] = deque(maxlen=EQUITY_HISTORY_SIZE)
        self._risk_history: deque[dict] = deque(maxlen=RISK_HISTORY_SIZE)
        self._log_entries: deque[dict] = deque(maxlen=LOG_BUFFER_SIZE)
        self._alerts: deque[dict] = deque(maxlen=ALERT_BUFFER_SIZE)

    async def update_state(self, data: dict) -> dict:
        data = validate_state(data)
        async with self._lock:
            state = copy.deepcopy(data)
            state["received_at"] = datetime.now(timezone.utc).isoformat()
            self._state = state
            self._last_update = time.time()
            account = state.get("account", {})
            if account:
                self._equity_history.append({
                    "timestamp": state["received_at"],
                    "equity": account.get("equity", 0),
                    "balance": account.get("balance", 0),
                    "free_margin": account.get("free_margin", 0),
                })
            risk = state.get("risk", {})
            if risk:
                self._risk_history.append({
                    "timestamp": state["received_at"],
                    "daily_risk_used_pct": risk.get("daily_risk_used_pct", 0),
                    "open_exposure_pct": risk.get("open_exposure_pct", 0),
                    "current_drawdown_pct": risk.get("current_drawdown_pct", 0),
                    "portfolio_risk_pct": risk.get("portfolio_risk_pct", 0),
                })

        return copy.deepcopy(state)

    async def get_state(self) -> dict:
        async with self._lock:
            return copy.deepcopy(self._state)

    async def get_positions(self) -> list:
        async with self._lock:
            return copy.deepcopy(self._state.get("positions", []))

    async def get_risk(self) -> dict:
        async with self._lock:
            return copy.deepcopy(self._state.get("risk", {}))

    async def get_performance(self) -> dict:
        async with self._lock:
            return copy.deepcopy(self._state.get("performance", {}))

    async def get_consensus(self, symbol: Optional[str] = None) -> dict:
        async with self._lock:
            consensus = copy.deepcopy(self._state.get("consensus", {}))
            if symbol and "symbols" in consensus:
                symbols = consensus["symbols"]
                if isinstance(symbols, dict) and isinstance(symbols.get(symbol), dict):
                    return {"symbol": symbol, **symbols[symbol]}
                return {}
            return consensus

    async def get_ai(self) -> dict:
        async with self._lock:
            return copy.deepcopy(self._state.get("ai", {}))

    async def get_strategies(self) -> list:
        async with self._lock:
            return copy.deepcopy(self._state.get("strategies", []))

    async def get_equity_history(self) -> list:
        async with self._lock:
            return copy.deepcopy(list(self._equity_history))

    async def get_risk_history(self) -> list:
        async with self._lock:
            return copy.deepcopy(list(self._risk_history))

    async def add_log(self, entry: dict) -> None:
        async with self._lock:
            self._log_entries.append(copy.deepcopy(entry))

    async def get_logs(self, limit: int = 100, tag: Optional[str] = None) -> list:
        limit = max(1, min(int(limit), LOG_BUFFER_SIZE))
        async with self._lock:
            entries = list(self._log_entries)
            if tag:
                entries = [entry for entry in entries if entry.get("tag") == tag]
            return copy.deepcopy(entries[-limit:])

    async def add_alert(self, severity: str, message: str) -> None:
        async with self._lock:
            self._alerts.append({
                "severity": severity,
                "message": message,
                "timestamp": time.time(),
            })

    async def get_alerts(self, limit: int = 50) -> list:
        limit = max(1, min(int(limit), ALERT_BUFFER_SIZE))
        async with self._lock:
            return copy.deepcopy(list(self._alerts)[-limit:])

    @property
    def last_update(self) -> float:
        return self._last_update
