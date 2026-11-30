"""Load and validate price plus signal data for the walk-forward engine.

Supports plain OHLCV CSVs and TrainingDataExporter.mq5 CSVs. Exporter files may
contain multiple symbols, which are kept separate to prevent cross-symbol trades.
"""

import csv
import math


def _to_float(value):
    try:
        number = float(value)
    except (ValueError, TypeError) as exc:
        raise ValueError(f"invalid numeric value: {value!r}") from exc
    if not math.isfinite(number):
        raise ValueError(f"non-finite numeric value: {value!r}")
    return number


def _to_int(value):
    number = _to_float(value)
    if not number.is_integer() or number not in (-1, 0, 1):
        raise ValueError(f"signal must be -1, 0, or 1: {value!r}")
    return int(number)


def _validated_data(opens, highs, lows, closes, spread, atr, strategies):
    lengths = {len(values) for values in (opens, highs, lows, closes, spread, atr)}
    if len(lengths) != 1 or not opens:
        raise ValueError("market-data columns must be non-empty and equal length")
    for index, (opening, high, low, close, spread_value, atr_value) in enumerate(
        zip(opens, highs, lows, closes, spread, atr)
    ):
        if min(opening, high, low, close) <= 0:
            raise ValueError(f"row {index}: prices must be positive")
        if not (low <= opening <= high and low <= close <= high):
            raise ValueError(f"row {index}: inconsistent OHLC bounds")
        if spread_value < 0 or atr_value < 0:
            raise ValueError(f"row {index}: spread and ATR must be non-negative")
    for name, (signals, confidences) in strategies.items():
        if len(signals) != len(closes) or len(confidences) != len(closes):
            raise ValueError(f"{name}: signal/confidence columns do not match price bars")
        if any(confidence < 0 or confidence > 1 for confidence in confidences):
            raise ValueError(f"{name}: confidence must be between 0 and 1")
    return {
        "opens": opens, "highs": highs, "lows": lows,
        "closes": closes, "spread": spread, "atr": atr,
        "strategies": strategies,
    }


def load_ohlc_signals(path):
    """Load a plain OHLCV + *_signal/*_confidence CSV."""
    opens, highs, lows, closes, spread, atr = [], [], [], [], [], []
    strategies = {}
    with open(path, "r", newline="", encoding="utf-8-sig") as handle:
        reader = csv.DictReader(handle)
        if not {"open", "high", "low", "close"}.issubset(reader.fieldnames or []):
            raise ValueError("CSV missing required OHLC columns")
        for row in reader:
            opens.append(_to_float(row.get("open")))
            highs.append(_to_float(row.get("high")))
            lows.append(_to_float(row.get("low")))
            closes.append(_to_float(row.get("close")))
            spread.append(_to_float(row.get("spread", 0.0)))
            atr.append(_to_float(row.get("atr", 0.0)))
            for column, value in row.items():
                if column.endswith("_signal"):
                    name = column[:-len("_signal")]
                    strategies.setdefault(name, [[], []])[0].append(_to_int(value))
                elif column.endswith("_confidence"):
                    name = column[:-len("_confidence")]
                    strategies.setdefault(name, [[], []])[1].append(_to_float(value))
    return _validated_data(opens, highs, lows, closes, spread, atr, strategies)


def load_exporter_csv(path):
    """Load one exporter symbol, deriving ATR from OHLC when absent."""
    opens, highs, lows, closes, spread, atr = [], [], [], [], [], []
    strategies = {}
    with open(path, "r", newline="", encoding="utf-8-sig") as handle:
        reader = csv.DictReader(handle)
        fields = reader.fieldnames or []
        if not {"open", "high", "low", "close"}.issubset(fields):
            raise ValueError("Exporter CSV missing OHLC columns; expected open/high/low/close")
        atr_column = next((column for column in fields if column.lower().startswith("atr")), None)
        for row in reader:
            opens.append(_to_float(row["open"]))
            highs.append(_to_float(row["high"]))
            lows.append(_to_float(row["low"]))
            closes.append(_to_float(row["close"]))
            spread.append(_to_float(row.get("spread", 0.0)))
            if atr_column:
                atr.append(_to_float(row[atr_column]))
            for column, value in row.items():
                if column.endswith("_signal"):
                    name = column[:-len("_signal")]
                    strategies.setdefault(name, [[], []])[0].append(_to_int(value))
                elif column.endswith("_confidence"):
                    name = column[:-len("_confidence")]
                    strategies.setdefault(name, [[], []])[1].append(_to_float(value))
    if atr_column is None:
        from simulator import compute_atr
        atr = compute_atr(highs, lows, closes, 14)
    return _validated_data(opens, highs, lows, closes, spread, atr, strategies)


def load_exporter_csv_by_symbol(path):
    """Split an exporter CSV into independently simulated symbol datasets."""
    groups = {}
    with open(path, "r", newline="", encoding="utf-8-sig") as handle:
        reader = csv.DictReader(handle)
        fields = reader.fieldnames or []
        if "symbol" not in fields:
            raise ValueError("Exporter CSV missing symbol column")
        atr_column = next((column for column in fields if column.lower().startswith("atr")), None)
        for row in reader:
            symbol = (row.get("symbol") or "").strip()
            if not symbol:
                raise ValueError("Exporter CSV contains an empty symbol")
            group = groups.setdefault(symbol, {
                "opens": [], "highs": [], "lows": [], "closes": [],
                "spread": [], "atr": [], "strategies": {},
            })
            group["opens"].append(_to_float(row.get("open")))
            group["highs"].append(_to_float(row.get("high")))
            group["lows"].append(_to_float(row.get("low")))
            group["closes"].append(_to_float(row.get("close")))
            group["spread"].append(_to_float(row.get("spread", 0.0)))
            if atr_column:
                group["atr"].append(_to_float(row[atr_column]))
            for column, value in row.items():
                if column.endswith("_signal"):
                    name = column[:-len("_signal")]
                    group["strategies"].setdefault(name, [[], []])[0].append(_to_int(value))
                elif column.endswith("_confidence"):
                    name = column[:-len("_confidence")]
                    group["strategies"].setdefault(name, [[], []])[1].append(_to_float(value))
    output = {}
    for symbol, group in groups.items():
        atr = group["atr"]
        if atr_column is None:
            from simulator import compute_atr
            atr = compute_atr(group["highs"], group["lows"], group["closes"], 14)
        output[symbol] = _validated_data(
            group["opens"], group["highs"], group["lows"], group["closes"],
            group["spread"], atr, group["strategies"],
        )
    return output


def estimate_cost_bps(spread_list, close_list):
    """Estimate round-turn basis-point cost from per-bar spread in points."""
    if not close_list:
        return 1.5
    representation = repr(close_list[0])
    decimals = len(representation.split(".")[1]) if "." in representation else 0
    point = 10.0 ** (-decimals)
    mean_spread = sum(spread_list) / len(spread_list)
    mean_close = sum(close_list) / len(close_list)
    if mean_close <= 0:
        return 1.5
    return mean_spread * point * 2.0 / mean_close * 1e4
