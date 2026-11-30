"""MT5 log file tailer — watches and parses tagged log entries in real-time."""

import asyncio
import codecs
import glob
import logging
import os
import re
from contextlib import suppress
from datetime import datetime
from typing import Any, Callable, Coroutine, Optional

from .config import LOG_DIR, LOG_POLL_INTERVAL

logger = logging.getLogger("dashboard.log_tailer")

LogCallback = Callable[[dict], Coroutine[Any, Any, None]]

# ---------------------------------------------------------------------------
# Tag parsing patterns
# ---------------------------------------------------------------------------

_TAG_PATTERNS: list[tuple[str, re.Pattern]] = [
    ("HEARTBEAT", re.compile(
        r'\[HEARTBEAT\]\s+scans=(\d+)\s+.*signals_generated=(\d+).*signals_validated=(\d+).*trades_opened=(\d+).*shadow_trades=(\d+).*spike_events=(\d+)'
    )),
    ("CONSENSUS-DIAG", re.compile(
        r'\[CONSENSUS-DIAG\]\s+symbol=(\S+)\s+strategy=(\S+)\s+type=(\S+)\s+Conf=([\d.]+)%?\s+Weight=([\d.]+)\s+Reason=(\S+)'
    )),
    ("AI-VOTE-ONNX", re.compile(
        r'\[AI-VOTE\]\[ONNX\]\s+symbol=(\S+)\s+votes=(\d+)\s+buy=(\d+)\s+sell=(\d+)\s+none=(\d+)\s+conf=([\d.]+)\s+reason=(\S+)'
    )),
    ("AI-VOTE-ENSEMBLE", re.compile(
        r'\[AI-VOTE\]\[Ensemble\]\s+symbol=(\S+)\s+votes=(\d+)\s+buy=(\d+)\s+sell=(\d+)\s+none=(\d+)\s+conf=([\d.]+)\s+reason=(\S+)'
    )),
    ("AI-VOTE-TRANSFORMER", re.compile(
        r'\[AI-VOTE\]\[Transformer\]\s+symbol=(\S+)\s+votes=(\d+)\s+buy=(\d+)\s+sell=(\d+)\s+none=(\d+)\s+conf=([\d.]+)\s+reason=(\S+)'
    )),
    ("SIGNAL-REJECTED", re.compile(
        r'\[SIGNAL-REJECTED\]\s+cycle=(\d+)\s+symbol=(\S+)\s+reason=([^|]+?)(?:\s+conf=([\d.]+))?.*quality=([\d.]+)'
    )),
    ("SHADOW-TRADE", re.compile(
        r'\[SHADOW-TRADE\]\s+cycle=(\d+)\s+symbol=(\S+)\s+signal=(\S+)\s+lot=([\d.]+)\s+conf=([\d.]+)'
    )),
    ("RISK-BUDGET", re.compile(
        r'\[RISK-BUDGET\]\s+.*effective[=/]([\d.]+).*entry[=/]([\d.]+).*mtm[=/]([\d.]+).*open_exposure[=/]([\d.]+)'
    )),
    ("SPIKE-ALARM", re.compile(
        r'\[SPIKE-ALARM\]\s+symbol=(\S+)\s+rate=([\d.]+)\s+baseline=([\d.]+)'
    )),
    ("PYTHON-BRIDGE-DASHBOARD", re.compile(
        r'\[PYTHON-BRIDGE-DASHBOARD\]\s+CONN:(\S+)\s+\|.*VER:(\S+)\s+\|.*REQS:(\d+)\s+\|.*OK:(\d+)\s+\|.*ERR:(\d+)'
    )),
]

# Generic tag extractor for any [TAG] not matched above
_GENERIC_TAG = re.compile(r'\[([A-Z][A-Z0-9_-]+)\]')


def _coerce_numeric(val: str) -> int | float | str:
    """Try to convert a string to int, then float, else keep as string."""
    try:
        return int(val)
    except ValueError:
        pass
    try:
        return float(val)
    except ValueError:
        pass
    # Strip trailing % and try again
    if val.endswith('%'):
        try:
            return float(val[:-1])
        except ValueError:
            pass
    return val


class MT5LogTailer:
    """Watches MT5 log files and parses tagged entries in real-time."""

    def __init__(self, log_dir: str = "", callback: Optional[LogCallback] = None) -> None:
        self._log_dir = log_dir or LOG_DIR
        self._callback = callback
        self._running = False
        self._current_file: Optional[str] = None
        self._file_offset: int = 0
        self._file_identity: Optional[tuple[int, int]] = None
        self._tail_anchor = b""
        self._observed_size = 0
        self._observed_mtime_ns = 0
        self._decoder: Optional[codecs.IncrementalDecoder] = None
        self._pending_line = ""
        self._stop_event = asyncio.Event()
        self._task: Optional[asyncio.Task] = None

    def _reset_reader(self) -> None:
        self._file_offset = 0
        self._tail_anchor = b""
        self._observed_size = 0
        self._observed_mtime_ns = 0
        self._decoder = None
        self._pending_line = ""

    @staticmethod
    def _identity(stat_result: os.stat_result) -> tuple[int, int]:
        return stat_result.st_dev, stat_result.st_ino

    @staticmethod
    def _read_anchor(handle, offset: int) -> bytes:
        if offset <= 0:
            return b""
        start = max(0, offset - 64)
        handle.seek(start)
        return handle.read(offset - start)

    def _activate_file(self, filepath: str) -> None:
        try:
            stat_result = os.stat(filepath)
        except OSError:
            return
        identity = self._identity(stat_result)
        if filepath == self._current_file and identity == self._file_identity:
            return
        self._current_file = filepath
        self._file_identity = identity
        self._reset_reader()
        self._file_offset = stat_result.st_size
        self._observed_size = stat_result.st_size
        self._observed_mtime_ns = stat_result.st_mtime_ns
        try:
            with open(filepath, "rb") as log_file:
                self._tail_anchor = self._read_anchor(log_file, self._file_offset)
        except OSError:
            self._file_offset = 0
        logger.info("Watching log file: %s", filepath)

    # -----------------------------------------------------------------------
    # Log file discovery
    # -----------------------------------------------------------------------

    def _discover_log_dir(self) -> Optional[str]:
        """Find the MT5 terminal log directory."""
        if self._log_dir:
            return self._log_dir if os.path.isdir(self._log_dir) else None

        # Search common MT5 log locations
        appdata = os.environ.get("APPDATA", "")
        if not appdata:
            return None

        metaquotes = os.path.join(appdata, "MetaQuotes", "Terminal")
        if not os.path.isdir(metaquotes):
            return None

        # Find the most recently modified Logs directory
        best_dir: Optional[str] = None
        best_mtime: float = 0.0
        for terminal_dir in glob.glob(os.path.join(metaquotes, "*", "Logs")):
            if os.path.isdir(terminal_dir):
                mtime = os.path.getmtime(terminal_dir)
                if mtime > best_mtime:
                    best_mtime = mtime
                    best_dir = terminal_dir

        return best_dir

    def _find_current_log_file(self, log_dir: str) -> Optional[str]:
        """Find the most recent YYYYMMDD.log file."""
        today = datetime.now().strftime("%Y%m%d")
        today_file = os.path.join(log_dir, f"{today}.log")
        if os.path.isfile(today_file):
            return today_file

        # Fall back to most recent .log file
        log_files = glob.glob(os.path.join(log_dir, "*.log"))
        if not log_files:
            return None
        return max(log_files, key=os.path.getmtime)

    # -----------------------------------------------------------------------
    # Parsing
    # -----------------------------------------------------------------------

    def parse_line(self, line: str) -> Optional[dict]:
        """Parse a single log line into structured data."""
        line = line.strip()
        if not line:
            return None

        # Try each specific tag pattern first
        for tag_name, pattern in _TAG_PATTERNS:
            m = pattern.search(line)
            if m:
                fields: dict[str, Any] = {}
                groups = m.groups()
                if tag_name == "HEARTBEAT" and len(groups) >= 6:
                    fields = {
                        "scans": _coerce_numeric(groups[0]),
                        "signals_generated": _coerce_numeric(groups[1]),
                        "signals_validated": _coerce_numeric(groups[2]),
                        "trades_opened": _coerce_numeric(groups[3]),
                        "shadow_trades": _coerce_numeric(groups[4]),
                        "spike_events": _coerce_numeric(groups[5]),
                    }
                elif tag_name == "CONSENSUS-DIAG" and len(groups) >= 6:
                    fields = {
                        "symbol": groups[0],
                        "strategy": groups[1],
                        "type": groups[2],
                        "confidence": _coerce_numeric(groups[3]),
                        "weight": _coerce_numeric(groups[4]),
                        "reason": groups[5],
                    }
                elif tag_name.startswith("AI-VOTE") and len(groups) >= 7:
                    fields = {
                        "symbol": groups[0],
                        "votes": _coerce_numeric(groups[1]),
                        "buy": _coerce_numeric(groups[2]),
                        "sell": _coerce_numeric(groups[3]),
                        "none": _coerce_numeric(groups[4]),
                        "confidence": _coerce_numeric(groups[5]),
                        "reason": groups[6],
                    }
                elif tag_name == "SIGNAL-REJECTED" and len(groups) >= 5:
                    fields = {
                        "cycle": _coerce_numeric(groups[0]),
                        "symbol": groups[1],
                        "reason": groups[2].strip(),
                        "confidence": _coerce_numeric(groups[3]) if groups[3] else 0,
                        "quality": _coerce_numeric(groups[4]),
                    }
                elif tag_name == "SHADOW-TRADE" and len(groups) >= 5:
                    fields = {
                        "cycle": _coerce_numeric(groups[0]),
                        "symbol": groups[1],
                        "signal": groups[2],
                        "lot": _coerce_numeric(groups[3]),
                        "confidence": _coerce_numeric(groups[4]),
                    }
                elif tag_name == "RISK-BUDGET" and len(groups) >= 4:
                    fields = {
                        "effective": _coerce_numeric(groups[0]),
                        "entry": _coerce_numeric(groups[1]),
                        "mtm": _coerce_numeric(groups[2]),
                        "open_exposure": _coerce_numeric(groups[3]),
                    }
                elif tag_name == "SPIKE-ALARM" and len(groups) >= 3:
                    fields = {
                        "symbol": groups[0],
                        "rate": _coerce_numeric(groups[1]),
                        "baseline": _coerce_numeric(groups[2]),
                    }
                elif tag_name == "PYTHON-BRIDGE-DASHBOARD" and len(groups) >= 5:
                    fields = {
                        "connection": groups[0],
                        "version": groups[1],
                        "requests": _coerce_numeric(groups[2]),
                        "ok": _coerce_numeric(groups[3]),
                        "errors": _coerce_numeric(groups[4]),
                    }

                return {
                    "tag": tag_name,
                    "timestamp": datetime.now().isoformat(),
                    "fields": fields,
                    "raw": line,
                }

        # Fallback: extract generic tag name
        m = _GENERIC_TAG.search(line)
        if m:
            return {
                "tag": m.group(1),
                "timestamp": datetime.now().isoformat(),
                "fields": {},
                "raw": line,
            }

        return None

    # -----------------------------------------------------------------------
    # Tailing
    # -----------------------------------------------------------------------

    async def _dispatch(self, entry: dict) -> None:
        """Send parsed entry to callback."""
        if self._callback:
            try:
                await self._callback(entry)
            except Exception as e:
                logger.error("Log callback error: %s", e)

    async def _read_new_lines(self, filepath: str) -> None:
        try:
            with open(filepath, "rb") as log_file:
                stat_result = os.fstat(log_file.fileno())
                file_size = stat_result.st_size
                identity = self._identity(stat_result)
                if identity != self._file_identity:
                    self._file_identity = identity
                    self._reset_reader()
                same_size_rewrite = (
                    self._decoder is not None
                    and self._file_offset == file_size == self._observed_size
                    and stat_result.st_mtime_ns != self._observed_mtime_ns
                )
                if self._file_offset > file_size or same_size_rewrite:
                    self._reset_reader()
                elif self._decoder is not None and self._tail_anchor and self._file_offset >= len(self._tail_anchor):
                    log_file.seek(self._file_offset - len(self._tail_anchor))
                    if log_file.read(len(self._tail_anchor)) != self._tail_anchor:
                        self._reset_reader()
                log_file.seek(self._file_offset)
                raw = log_file.read()
                self._file_offset = log_file.tell()
                self._tail_anchor = self._read_anchor(log_file, self._file_offset)
                self._observed_size = file_size
                self._observed_mtime_ns = stat_result.st_mtime_ns

            if not raw:
                return
            if self._decoder is None:
                if raw.startswith(codecs.BOM_UTF16_LE):
                    encoding = "utf-16"
                elif raw.startswith(codecs.BOM_UTF8[:2]) and len(raw) < 3:
                    self._file_offset -= len(raw)
                    return
                elif raw.startswith(codecs.BOM_UTF8):
                    encoding = "utf-8-sig"
                elif len(raw) < 4 and b"\n" not in raw and b"\r" not in raw:
                    self._file_offset -= len(raw)
                    return
                elif raw[:256].count(b"\x00") > max(4, len(raw) // 4):
                    encoding = "utf-16-le"
                else:
                    encoding = "utf-8"
                self._decoder = codecs.getincrementaldecoder(encoding)(errors="replace")

            decoded = self._pending_line + self._decoder.decode(raw, final=False)
            lines = decoded.splitlines(keepends=True)
            if lines and not lines[-1].endswith(("\n", "\r")):
                self._pending_line = lines.pop()
            else:
                self._pending_line = ""
            for line in lines:
                entry = self.parse_line(line)
                if entry:
                    await self._dispatch(entry)
        except FileNotFoundError:
            logger.warning("Log file disappeared: %s", filepath)
        except Exception as exc:
            logger.error("Error reading log file: %s", exc)

    async def start(self) -> None:
        self._running = True
        self._stop_event.clear()
        self._task = asyncio.current_task()
        logger.info("MT5 log tailer starting...")
        try:
            try:
                from watchfiles import awatch
            except ImportError:
                logger.info("watchfiles not available, using polling")
                await self._run_with_polling()
            else:
                await self._run_with_watchfiles(awatch)
        finally:
            self._task = None

    async def stop(self) -> None:
        self._running = False
        self._stop_event.set()
        task = self._task
        if task is not None and task is not asyncio.current_task():
            task.cancel()
            with suppress(asyncio.CancelledError):
                await task

    async def _run_with_polling(self) -> None:
        while self._running:
            log_dir = self._discover_log_dir()
            if log_dir:
                filepath = self._find_current_log_file(log_dir)
                if filepath:
                    self._activate_file(filepath)
                    await self._read_new_lines(filepath)
            try:
                await asyncio.wait_for(self._stop_event.wait(), timeout=LOG_POLL_INTERVAL)
            except asyncio.TimeoutError:
                pass

    async def _run_with_watchfiles(self, awatch) -> None:
        log_dir = self._discover_log_dir()
        if not log_dir:
            logger.warning("No MT5 log directory found, falling back to polling")
            await self._run_with_polling()
            return

        filepath = self._find_current_log_file(log_dir)
        if filepath:
            self._activate_file(filepath)

        async for changes in awatch(log_dir):
            if not self._running:
                break
            if not any(str(path).endswith(".log") for _, path in changes):
                continue
            filepath = self._find_current_log_file(log_dir)
            if filepath:
                self._activate_file(filepath)
                await self._read_new_lines(filepath)
