from __future__ import annotations

import csv
import json
import math
import os
import re
import struct
from dataclasses import dataclass
from datetime import datetime, timedelta
from pathlib import Path
from typing import Iterable, List, Optional, Sequence, Tuple

import numpy as np
import pandas as pd
import torch
from sklearn.preprocessing import StandardScaler
from torch.utils.data import DataLoader, Dataset


FEATURE_COUNT = 57
BASE_FEATURE_COUNT = 57
DERIV_SIGNAL_FEATURES = 8
DERIV_FAMILY_COUNT = 18
DERIV_FEATURE_COUNT = DERIV_SIGNAL_FEATURES + DERIV_FAMILY_COUNT  # 26
NATIVE70_SYMBOLS = (
    "Crash 1000 Index", "Boom 1000 Index", "Volatility 75 Index",
    "Volatility 10 (1s) Index", "Jump 10 Index", "Jump 25 Index",
    "Step Index", "Step Index 200", "EURUSD", "AUDUSD", "GBPUSD",
    "USDJPY", "GBPJPY",
)
NATIVE70_HEADER = [
    "symbol", "timeframe", "date", "open", "high", "low", "close", "volume", "spread",
    *[f"feature_{index:02d}" for index in range(70)], "family_id", "asset_class",
]
NATIVE70_MAX_DATASET_BYTES = 40_000_000_000


def get_feature_count(family_id: int = -1, asset_class: int = -1) -> int:
    """Return feature count based on family_id or asset_class.

    Priority: family_id (Deriv) > asset_class (non-Deriv) > base only.
    - family_id >= 0 → 57 + 26 = 83 (Deriv family features)
    - asset_class >= 0 → 57 + asset-class extras (3/4/4/3)
    - neither → 57 (universal base)
    """
    if family_id >= 0:
        return BASE_FEATURE_COUNT + DERIV_FEATURE_COUNT
    if asset_class >= 0:
        return get_asset_class_feature_count(asset_class)
    return BASE_FEATURE_COUNT


@dataclass
class PipelineMetadata:
    seq_len: int
    n_features: int
    train_size: int
    val_size: int
    test_size: int
    annualization: float
    scaler_path: Optional[str]
    feature_profile: str = "python57"


class TradingDataset(Dataset):
    def __init__(
        self,
        X: np.ndarray,
        y: np.ndarray,
        weights: Optional[np.ndarray] = None,
        returns: Optional[np.ndarray] = None,
    ) -> None:
        self.X = torch.tensor(X, dtype=torch.float32)
        self.y = torch.tensor(y, dtype=torch.long)
        self.weights = torch.tensor(
            weights if weights is not None else np.ones(len(y), dtype=np.float32),
            dtype=torch.float32,
        )
        self.returns = torch.tensor(
            returns if returns is not None else np.zeros(len(y), dtype=np.float32),
            dtype=torch.float32,
        )

    def __len__(self) -> int:
        return len(self.y)

    def __getitem__(self, index: int):
        return self.X[index], self.y[index], self.weights[index], self.returns[index]


def save_scaler_to_bin(scaler: StandardScaler, output_path: str) -> None:
    output = Path(output_path)
    output.parent.mkdir(parents=True, exist_ok=True)
    n = len(scaler.mean_)
    with output.open("wb") as handle:
        handle.write(struct.pack("<i", n))
        handle.write(struct.pack(f"<{n}d", *scaler.mean_))
        handle.write(struct.pack(f"<{n}d", *scaler.scale_))


def compute_atr(
    high: np.ndarray,
    low: np.ndarray,
    close: np.ndarray,
    period: int = 14,
) -> np.ndarray:
    tr = np.maximum(
        high[1:] - low[1:],
        np.maximum(np.abs(high[1:] - close[:-1]), np.abs(low[1:] - close[:-1])),
    )
    atr = np.zeros(len(close), dtype=np.float64)
    if period <= len(tr):
        atr[period] = tr[:period].mean()
        for i in range(period + 1, len(close)):
            atr[i] = (atr[i - 1] * (period - 1) + tr[i - 1]) / period
    atr[:period] = tr[:period].mean() if len(tr) >= period else tr.mean()
    return atr


def triple_barrier_labels(
    close: np.ndarray,
    high: np.ndarray,
    low: np.ndarray,
    atr: np.ndarray,
    k: float = 1.5,
    vertical_bars: int = 20,
) -> np.ndarray:
    return triple_barrier_labels_with_ends(close, high, low, atr, k, vertical_bars)[0]


def triple_barrier_labels_with_ends(
    close: np.ndarray,
    high: np.ndarray,
    low: np.ndarray,
    atr: np.ndarray,
    k: float = 1.5,
    vertical_bars: int = 20,
) -> Tuple[np.ndarray, np.ndarray]:
    if vertical_bars < 1:
        raise ValueError("vertical_bars must be positive")
    if not (len(close) == len(high) == len(low) == len(atr)):
        raise ValueError("OHLC and ATR arrays must have identical lengths")

    n = len(close)
    labels = np.zeros(n, dtype=np.int8)
    end_bars = np.minimum(np.arange(n, dtype=np.int32) + vertical_bars, max(0, n - 1))
    for i in range(max(0, n - vertical_bars)):
        if atr[i] <= 0:
            continue
        upper = close[i] + k * atr[i]
        lower = close[i] - k * atr[i]
        for j in range(i + 1, min(i + vertical_bars + 1, n)):
            # Stop is checked first: when one bar touches both barriers, the conservative outcome is the loss.
            if low[j] <= lower:
                labels[i] = -1
                end_bars[i] = j
                break
            if high[j] >= upper:
                labels[i] = 1
                end_bars[i] = j
                break
    return labels, end_bars


def compute_uniqueness_weights(
    event_indices: Sequence[int],
    vertical_bars: int,
    total_bars: int,
) -> np.ndarray:
    event_indices = np.asarray(event_indices, dtype=np.int32)
    if len(event_indices) == 0:
        return np.zeros(0, dtype=np.float32)

    concurrency = np.zeros(total_bars, dtype=np.float32)
    for idx in event_indices:
        end = min(int(idx) + vertical_bars, total_bars)
        concurrency[int(idx) : end] += 1.0

    raw_weights = np.zeros(len(event_indices), dtype=np.float32)
    for i, idx in enumerate(event_indices):
        end = min(int(idx) + vertical_bars, total_bars)
        raw_weights[i] = np.mean(1.0 / np.maximum(concurrency[int(idx) : end], 1e-9))

    total = raw_weights.sum()
    if total > 1e-9:
        raw_weights = raw_weights / total * len(event_indices)
    return raw_weights


def compute_forward_returns(
    prices: np.ndarray,
    event_indices: Sequence[int],
    holding_bars: int = 10,
    spread: Optional[np.ndarray] = None,
) -> np.ndarray:
    event_indices = np.asarray(event_indices, dtype=np.int32)
    if spread is not None and len(spread) != len(prices):
        raise ValueError("Spread and prices must align")
    returns = np.zeros(len(event_indices), dtype=np.float32)
    for i, idx in enumerate(event_indices):
        end = min(int(idx) + holding_bars, len(prices) - 1)
        entry_price = max(float(prices[int(idx)]), 1e-10)
        returns[i] = (prices[end] - prices[int(idx)]) / entry_price
        if spread is not None:
            returns[i] -= float(spread[int(idx)]) / entry_price
    return returns


def cusum_filter(
    close: np.ndarray,
    threshold_multiplier: float = 1.0,
    atr: Optional[np.ndarray] = None,
) -> List[int]:
    if atr is None:
        atr = np.ones(len(close), dtype=np.float64)
    events: List[int] = []
    s_pos, s_neg = 0.0, 0.0
    for i in range(1, len(close)):
        ret = float(np.log(close[i] / (close[i - 1] + 1e-12)))
        thresh = max(1e-8, threshold_multiplier * (float(atr[i]) / (float(close[i]) + 1e-9)))
        s_pos = max(0.0, s_pos + ret)
        s_neg = min(0.0, s_neg + ret)
        if s_pos > thresh:
            events.append(i)
            s_pos = 0.0
        elif s_neg < -thresh:
            events.append(i)
            s_neg = 0.0
    return events


def _lag(values: np.ndarray, periods: int) -> np.ndarray:
    values = np.asarray(values)
    if periods <= 0:
        return values.copy()
    lagged = np.zeros_like(values)
    if periods < len(values):
        lagged[periods:] = values[:-periods]
    return lagged


def _ema(x: np.ndarray, period: int) -> np.ndarray:
    alpha = 2.0 / (period + 1)
    result = np.empty_like(x, dtype=np.float64)
    result[0] = x[0]
    for i in range(1, len(x)):
        result[i] = alpha * x[i] + (1 - alpha) * result[i - 1]
    return result


def _sma(x: np.ndarray, period: int) -> np.ndarray:
    return pd.Series(x).rolling(period, min_periods=1).mean().values


def _rsi(close: np.ndarray, period: int) -> np.ndarray:
    delta = np.diff(close, prepend=close[0]).astype(np.float64)
    avg_gain = _ema(np.maximum(delta, 0.0), period)
    avg_loss = _ema(np.maximum(-delta, 0.0), period)
    rs = avg_gain / (avg_loss + 1e-9)
    return (100.0 - 100.0 / (1.0 + rs)) / 100.0


def _bb_pct_b(close: np.ndarray, period: int = 20, mult: float = 2.0) -> np.ndarray:
    mid = _sma(close, period)
    std = pd.Series(close).rolling(period, min_periods=1).std(ddof=0).fillna(0).values
    upper = mid + mult * std
    lower = mid - mult * std
    return (close - lower) / (upper - lower + 1e-9)


def _bb_width(close: np.ndarray, period: int = 20, mult: float = 2.0) -> np.ndarray:
    mid = _sma(close, period)
    std = pd.Series(close).rolling(period, min_periods=1).std(ddof=0).fillna(0).values
    return (2 * mult * std) / (mid + 1e-9)


def _macd_hist_norm(
    close: np.ndarray,
    high: np.ndarray,
    low: np.ndarray,
    fast: int = 12,
    slow: int = 26,
    sig: int = 9,
) -> np.ndarray:
    macd = _ema(close, fast) - _ema(close, slow)
    signal = _ema(macd, sig)
    hist = macd - signal
    atr = compute_atr(high, low, close, 14)
    return hist / (atr + 1e-9)


def _rolling_zscore(x: np.ndarray, period: int) -> np.ndarray:
    series = pd.Series(x.astype(np.float64))
    mean = series.rolling(period, min_periods=2).mean()
    std = series.rolling(period, min_periods=2).std(ddof=0)
    return ((series - mean) / (std + 1e-9)).fillna(0.0).values


def _cci(high: np.ndarray, low: np.ndarray, close: np.ndarray, period: int = 14) -> np.ndarray:
    tp = (high + low + close) / 3.0
    sma = _sma(tp, period)
    mad = (
        pd.Series(tp)
        .rolling(period)
        .apply(lambda x: np.mean(np.abs(x - x.mean())), raw=True)
        .fillna(1e-9)
        .values
    )
    return (tp - sma) / (0.015 * mad + 1e-9) / 200.0


def _parkinson_vol(high: np.ndarray, low: np.ndarray, period: int = 14) -> np.ndarray:
    log_hl = np.log((high + 1e-9) / (low + 1e-9)) ** 2
    factor = 1.0 / (4.0 * np.log(2))
    return np.sqrt(pd.Series(factor * log_hl).rolling(period, min_periods=1).mean().values)


def build_deriv_family_features(
    close: np.ndarray,
    high: np.ndarray,
    low: np.ndarray,
    volume: np.ndarray,
    family_id: int,
) -> List[np.ndarray]:
    """Deriv synthetic index family-specific features (26 columns: 8 signal + 18 one-hot).

    Family IDs aligned with MQL5 ENUM_DERIV_FAMILY:
      0=CrashBoom, 1=Volatility, 2=Step, 3=Jump, 4=DEX,
      5=MultiStep, 6=Exponential, 7=Hybrid, 8=RangeBreak,
      9=SkewStep, 10=VolSwitch, 11=DriftSwitch, 12=Trek,
      13=Tactical, 14=Derived, 15=StableSpread, 16=PairsArbitrage,
      17=SpotVolatility
    """
    n = len(close)
    atr14 = compute_atr(high, low, close, 14)
    atr5 = compute_atr(high, low, close, 5)

    deriv_features: List[np.ndarray] = []

    # === SIGNAL FEATURE 1: Tick velocity z-score ===
    tick_velocity = np.concatenate([[0.0], np.diff(close)])
    deriv_features.append(_rolling_zscore(tick_velocity, 20))

    # === SIGNAL FEATURE 2: Direction accumulation (consecutive same-direction ticks) ===
    direction = np.sign(np.diff(close, prepend=close[0]))
    dir_accum = np.zeros(n, dtype=np.float64)
    for i in range(1, n):
        if direction[i] == direction[i - 1] and direction[i] != 0:
            dir_accum[i] = dir_accum[i - 1] + 1
        else:
            dir_accum[i] = 0
    deriv_features.append(dir_accum / 20.0)

    # === SIGNAL FEATURE 3: ATR compression ratio (pre-spike "coiling") ===
    atr_ratio = atr14 / (_sma(atr14, 50) + 1e-9)
    deriv_features.append(atr_ratio)

    # === SIGNAL FEATURE 4: Spike magnitude z-score ===
    spike_mag = np.abs(np.diff(close, prepend=close[0])) / (atr14 + 1e-9)
    deriv_features.append(_rolling_zscore(spike_mag, 50))

    # === SIGNAL FEATURE 5: OU process residual (mean-reversion strength) ===
    ou_residual = (close - _ema(close, 50)) / (atr14 + 1e-9)
    deriv_features.append(ou_residual)

    # === SIGNAL FEATURE 6: Step frequency (discrete movement detection) ===
    step_changes = np.abs(np.diff(close, prepend=close[0])) > 0
    step_freq = pd.Series(step_changes.astype(np.float64)).rolling(20).mean().fillna(0).values
    deriv_features.append(step_freq)

    # === SIGNAL FEATURE 7: Range bound score (distance from BB midpoint) ===
    bb_pct = _bb_pct_b(close, 20, 2.0)
    range_score = 2.0 * np.abs(bb_pct - 0.5)
    deriv_features.append(range_score)

    # === SIGNAL FEATURE 8: Bars since last extreme move ===
    extreme_move = np.abs(np.diff(close, prepend=close[0])) > (2.0 * atr14)
    bars_since_extreme = np.zeros(n, dtype=np.float64)
    for i in range(1, n):
        if extreme_move[i]:
            bars_since_extreme[i] = 0
        else:
            bars_since_extreme[i] = bars_since_extreme[i - 1] + 1
    deriv_features.append(np.clip(bars_since_extreme / 100.0, 0, 1))

    # === FAMILY ONE-HOT ENCODING (18 families) ===
    for fid in range(DERIV_FAMILY_COUNT):
        deriv_features.append(np.full(n, 1.0 if family_id == fid else 0.0, dtype=np.float64))

    return deriv_features


# Batch 103: Asset-class-specific feature builders

def build_forex_features(close, high, low, volume, spread):
    """Forex-specific features: spread z-score, correlation proxy, carry return."""
    n = len(close)
    spread_z = _rolling_zscore(spread, 20) if len(spread) >= 20 else np.zeros(n)
    corr_proxy = _rolling_zscore(close, 50) if n >= 50 else np.zeros(n)
    carry = np.zeros(n)  # Populated from broker swap data
    return np.column_stack([spread_z, corr_proxy, carry])


def build_metals_features(close, high, low, volume):
    """Metals-specific features: vol-of-vol, session timing, trend strength, vol regime."""
    n = len(close)
    atr14 = compute_atr(high, low, close, 14) if n >= 14 else np.ones(n)
    vol_of_vol = _rolling_zscore(atr14, 50) if n >= 50 else np.zeros(n)
    # Session proxy (simplified - real implementation uses timestamps)
    session_ny = np.zeros(n)  # Placeholder: populated from timestamps
    trend_strength = (close - _ema(close, 50)) / (atr14 + 1e-9) if n >= 50 else np.zeros(n)
    vol_regime = atr14 / (_sma(atr14, 50) + 1e-9) if n >= 50 else np.ones(n)
    return np.column_stack([vol_of_vol, session_ny, trend_strength, vol_regime])


def build_indices_features(close, high, low, volume, timestamps=None):
    """Indices-specific features: overnight gap, circadian, BB width, vol spike."""
    n = len(close)
    overnight_gap = np.zeros(n)
    if n > 1:
        overnight_gap[1:] = close[1:] / close[:-1] - 1.0
    circadian = np.zeros(n)  # Placeholder: populated from timestamps
    bb_width = _bb_width(close, 20, 2.0) if n >= 20 else np.ones(n)
    vol_spike = volume / (_sma(volume, 20) + 1e-9) if n >= 20 else np.ones(n)
    return np.column_stack([overnight_gap, circadian, bb_width, vol_spike])


def build_energies_features(close, high, low, volume):
    """Energies-specific features: inventory proxy, seasonality, contango."""
    n = len(close)
    inventory_proxy = _rolling_zscore(close, 50) if n >= 50 else np.zeros(n)
    seasonality = np.zeros(n)  # Placeholder: populated from timestamps
    contango = np.zeros(n)  # Placeholder: populated from futures curve
    return np.column_stack([inventory_proxy, seasonality, contango])


def get_asset_class_feature_count(asset_class: int) -> int:
    """Get total feature count for a non-Deriv asset class."""
    base = BASE_FEATURE_COUNT
    extras = {0: 3, 1: 4, 2: 4, 3: 3}  # forex, metals, indices, energies
    return base + extras.get(asset_class, 0)


def build_feature_matrix(
    open_: np.ndarray,
    high: np.ndarray,
    low: np.ndarray,
    close: np.ndarray,
    volume: np.ndarray,
    family_id: int = -1,
    asset_class: int = -1,
) -> np.ndarray:
    n = len(close)
    log_ret = np.concatenate([[0.0], np.log(close[1:] / (close[:-1] + 1e-12))])
    atr14 = compute_atr(high, low, close, 14)
    atr50 = compute_atr(high, low, close, 50)
    atr5 = compute_atr(high, low, close, 5)
    macd_norm = _macd_hist_norm(close, high, low, 12, 26, 9)

    cols = [
        log_ret,
        log_ret / (atr14 + 1e-9),
        (close - low) / (high - low + 1e-9),
        np.log(volume.astype(np.float64) + 1.0),
        atr14 / (close + 1e-9),
        np.log(close / (_ema(close, 8) + 1e-9) + 1e-9),
        np.log(close / (_ema(close, 21) + 1e-9) + 1e-9),
        np.log(close / (_ema(close, 50) + 1e-9) + 1e-9),
        np.log(_ema(close, 8) / (_ema(close, 21) + 1e-9) + 1e-9),
        np.log(_ema(close, 21) / (_ema(close, 50) + 1e-9) + 1e-9),
        _rsi(close, 14),
        _rsi(close, 7),
        _bb_pct_b(close, 20, 2.0),
        _bb_width(close, 20, 2.0),
        macd_norm,
        atr14 / (atr50 + 1e-9),
        _parkinson_vol(high, low, 14),
        volume / (_sma(volume.astype(np.float64), 20) + 1e-9),
        np.zeros(n, dtype=np.float64),
        np.zeros(n, dtype=np.float64),
        np.zeros(n, dtype=np.float64),
        np.zeros(n, dtype=np.float64),
        _lag(log_ret, 1),
        _lag(log_ret, 5),
        _lag(log_ret, 20),
        _rolling_zscore(close.astype(np.float64), 20),
        _rolling_zscore(close.astype(np.float64), 50),
        (high - low) / (close + 1e-9),
        _rolling_zscore(high - low, 20),
        _cci(high, low, close, 14),
        _lag(log_ret / (atr14 + 1e-9), 2),
        _lag(log_ret / (atr14 + 1e-9), 3),
        _lag(log_ret / (atr14 + 1e-9), 5),
        _lag(log_ret / (atr14 + 1e-9), 8),
        _lag(log_ret / (atr14 + 1e-9), 13),
        _rolling_zscore(volume.astype(np.float64), 20),
        _lag(_rsi(close, 14), 1),
        _lag(_rsi(close, 14), 3),
        _lag(_bb_pct_b(close, 20, 2.0), 1),
        _lag(_bb_pct_b(close, 20, 2.0), 3),
        _rolling_zscore(_rsi(close, 14), 20),
        _rolling_zscore(_rsi(close, 7), 20),
        macd_norm,
        _lag(macd_norm, 1),
        atr14 / (atr5 + 1e-9),
        _rolling_zscore(atr14, 20),
        _lag(log_ret, 10),
        _lag(log_ret, 15),
        (close - _sma(close, 50)) / (atr14 + 1e-9),
        (close - _sma(close, 200)) / (atr14 + 1e-9),
        _rolling_zscore(_lag(log_ret, 1) * log_ret, 20),
        _rolling_zscore(_lag(log_ret, 5) * log_ret, 20),
        (close - _ema(close, 100)) / (atr50 + 1e-9),
        _rolling_zscore(volume.astype(np.float64), 50),
        atr50 / (atr14 + 1e-9),
        np.zeros(n, dtype=np.float64),
        np.ones(n, dtype=np.float64),
    ]

    # Extend with Deriv family-specific features if family_id is set
    if family_id >= 0:
        deriv_feats = build_deriv_family_features(close, high, low, volume, family_id)
        cols.extend(deriv_feats)
    elif asset_class >= 0:
        if asset_class == 0:      # FOREX
            ext = build_forex_features(close, high, low, volume, volume)
        elif asset_class == 1:    # METALS
            ext = build_metals_features(close, high, low, volume)
        elif asset_class == 2:    # INDICES
            ext = build_indices_features(close, high, low, volume)
        elif asset_class == 3:    # ENERGIES
            ext = build_energies_features(close, high, low, volume)
        else:
            ext = np.zeros((n, 0))
        cols.extend([ext[:, i] for i in range(ext.shape[1])])

    features = np.column_stack(cols).astype(np.float32)
    return np.nan_to_num(features, nan=0.0, posinf=3.0, neginf=-3.0)


def exported_feature_columns(frame: pd.DataFrame) -> List[str]:
    feature_cols = [col for col in frame.columns if col.startswith("feature_")]
    def sort_key(name: str) -> int:
        try:
            return int(name.split("_")[1])
        except (IndexError, ValueError):
            return 10**9
    return sorted(feature_cols, key=sort_key)


def add_calendar_features(features: np.ndarray, timestamps: pd.DatetimeIndex) -> np.ndarray:
    dow = timestamps.dayofweek.values / 6.0
    hod = timestamps.hour.values / 23.0
    features[:, 18] = np.sin(2 * np.pi * dow)
    features[:, 19] = np.cos(2 * np.pi * dow)
    features[:, 20] = np.sin(2 * np.pi * hod)
    features[:, 21] = np.cos(2 * np.pi * hod)
    return features


def prepare_sequences(
    features: np.ndarray,
    labels: np.ndarray,
    weights: np.ndarray,
    returns: np.ndarray,
    timestamps: np.ndarray,
    seq_len: int,
    sample_indices: Sequence[int],
    label_end_indices: Optional[Sequence[int]] = None,
) -> Tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
    X, y, w, r, ts, label_end_ts = [], [], [], [], [], []
    if not (len(sample_indices) == len(weights) == len(returns)):
        raise ValueError("sample_indices, weights, and returns must align")
    if label_end_indices is not None and len(label_end_indices) != len(sample_indices):
        raise ValueError("label_end_indices must align with sample_indices")

    for position, sample_index in enumerate(sample_indices):
        sample_index = int(sample_index)
        if sample_index < seq_len - 1 or sample_index >= len(features):
            continue
        label_end_index = int(label_end_indices[position]) if label_end_indices is not None else sample_index
        if label_end_index < sample_index or label_end_index >= len(timestamps):
            raise ValueError("label_end_indices must be at or after each sample and within timestamps")
        X.append(features[sample_index - seq_len + 1 : sample_index + 1])
        y.append(int(labels[sample_index]) + 1)
        w.append(float(weights[position]))
        r.append(float(returns[position]))
        ts.append(timestamps[sample_index])
        label_end_ts.append(timestamps[label_end_index])

    return (
        np.asarray(X, dtype=np.float32),
        np.asarray(y, dtype=np.int64),
        np.asarray(w, dtype=np.float32),
        np.asarray(r, dtype=np.float32),
        np.asarray(ts),
        np.asarray(label_end_ts),
    )


def _split_arrays(
    X: np.ndarray,
    y: np.ndarray,
    weights: np.ndarray,
    returns: np.ndarray,
    timestamps: np.ndarray,
    label_end_timestamps: np.ndarray,
    train_ratio: float,
    val_ratio: float,
) -> Tuple[Tuple[np.ndarray, ...], Tuple[np.ndarray, ...], Tuple[np.ndarray, ...]]:
    n = len(X)
    if n < 48:
        raise ValueError("Not enough prepared samples to split safely.")
    if not all(
        len(array) == n
        for array in (y, weights, returns, timestamps, label_end_timestamps)
    ):
        raise ValueError("split arrays and label intervals must align")
    if np.any(pd.to_datetime(label_end_timestamps) < pd.to_datetime(timestamps)):
        raise ValueError("label end timestamps cannot precede sample timestamps")

    order = np.argsort(timestamps, kind="stable")
    X, y, weights, returns, timestamps, label_end_timestamps = (
        array[order]
        for array in (X, y, weights, returns, timestamps, label_end_timestamps)
    )
    train_end = int(n * train_ratio)
    val_end = int(n * (train_ratio + val_ratio))
    train_end = max(24, min(train_end, n - 24))
    val_end = max(train_end + 12, min(val_end, n - 12))
    train_cutoff = timestamps[train_end]
    val_cutoff = timestamps[val_end]
    idx = np.arange(n)
    train_sel = idx[(timestamps < train_cutoff) & (label_end_timestamps < train_cutoff)]
    val_sel = idx[
        (timestamps >= train_cutoff)
        & (timestamps < val_cutoff)
        & (label_end_timestamps < val_cutoff)
    ]
    test_sel = idx[timestamps >= val_cutoff]
    if not len(train_sel) or not len(val_sel) or not len(test_sel):
        raise ValueError("Purging left an empty train, validation, or test split")

    def take(sel: np.ndarray) -> Tuple[np.ndarray, ...]:
        return (X[sel], y[sel], weights[sel], returns[sel], timestamps[sel], label_end_timestamps[sel])

    return take(train_sel), take(val_sel), take(test_sel)


def _estimate_annualization_factor(timestamps: np.ndarray) -> float:
    if len(timestamps) < 3:
        return 252.0
    ts = pd.to_datetime(pd.Series(timestamps)).astype("int64") // 10**9
    deltas = np.diff(ts.to_numpy(dtype=np.int64))
    deltas = deltas[deltas > 0]
    if len(deltas) == 0:
        return 252.0
    median_seconds = float(np.median(deltas))
    if median_seconds <= 0:
        return 252.0
    return max(1.0, (365.25 * 24.0 * 3600.0) / median_seconds)


def validate_exported_feature_schema(
    columns: List[str],
    family_id: int = -1,
    asset_class: int = -1,
    expected_feature_count: Optional[int] = None,
) -> None:
    indices = []
    for column in columns:
        try:
            indices.append(int(column.split("_", 1)[1]))
        except (IndexError, ValueError) as exc:
            raise ValueError(f"Invalid exported feature column: {column}") from exc
    if indices != list(range(len(indices))):
        raise ValueError("Exported feature columns must be contiguous and start at feature_0")
    schema_count = get_feature_count(family_id, asset_class)
    if expected_feature_count is not None:
        if expected_feature_count <= 0:
            raise ValueError("Expected feature count must be positive")
        if (family_id >= 0 or asset_class >= 0) and expected_feature_count != schema_count:
            raise ValueError(
                f"Deployment feature count {expected_feature_count} conflicts with "
                f"schema count {schema_count}"
            )
    expected = schema_count if expected_feature_count is None else expected_feature_count
    if len(indices) != expected:
        raise ValueError(
            f"Exported feature schema has {len(indices)} columns; expected {expected} "
            f"for family_id={family_id}, asset_class={asset_class}"
        )


def _native_symbol_classification(symbol: str) -> tuple[int, int]:
    if symbol.startswith(("Crash", "Boom")):
        return 0, -1
    if symbol.startswith("Volatility"):
        return 1, -1
    if symbol.startswith("Step"):
        return 2, -1
    if symbol.startswith("Jump"):
        return 3, -1
    return -1, 0


def _native_expected_chunks(from_date: datetime, to_date: datetime, chunk_days: int) -> list[tuple[datetime, datetime]]:
    chunks = []
    cursor = from_date
    step = timedelta(days=chunk_days)
    while cursor < to_date:
        end = min(cursor + step - timedelta(seconds=1), to_date)
        chunks.append((cursor, end))
        cursor += step
    return chunks


def _native_chunk_bounds_from_filename(path: Path, expected: list[tuple[datetime, datetime]]) -> tuple[datetime, datetime]:
    match = re.match(r"^.+_PERIOD_[A-Z0-9]+_(\d{8})_(\d{8})\.csv$", path.name)
    if not match:
        raise ValueError(f"Native chunk filename does not encode its schedule: {path.name}")
    start_date = datetime.strptime(match.group(1), "%Y%m%d").date()
    end_date = datetime.strptime(match.group(2), "%Y%m%d").date()
    for start, end in expected:
        if start.date() == start_date and end.date() == end_date:
            return start, end
    raise ValueError(f"Native chunk is outside the declared schedule: {path.name}")


def verify_native_export(
    directory: str | Path,
    expected_symbols: Optional[Sequence[str]] = None,
    max_dataset_bytes: int = NATIVE70_MAX_DATASET_BYTES,
) -> dict:
    root = Path(directory)
    manifest_path = root / "manifest.json"
    if not manifest_path.is_file():
        raise ValueError("Native export manifest.json is missing")
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    if manifest.get("schema_version") != 1 or manifest.get("feature_profile") != "mt5-native70":
        raise ValueError("Unsupported native export manifest schema")
    if manifest.get("sequence_length") != 60 or manifest.get("feature_count") != 70:
        raise ValueError("Native export must declare sequence length 60 and feature count 70")
    configured = tuple(expected_symbols or NATIVE70_SYMBOLS)
    requested = manifest.get("symbols_requested")
    if requested != list(configured):
        raise ValueError("Manifest does not match the configured symbol universe")
    declared_cap = int(manifest.get("max_dataset_bytes", 0))
    if declared_cap <= 0 or declared_cap > NATIVE70_MAX_DATASET_BYTES:
        raise ValueError("Manifest exceeds the hard dataset byte cap")
    if max_dataset_bytes <= 0 or max_dataset_bytes > NATIVE70_MAX_DATASET_BYTES:
        raise ValueError("Requested dataset byte cap exceeds the hard ceiling")
    cap = min(declared_cap, max_dataset_bytes, NATIVE70_MAX_DATASET_BYTES)
    files = [path for path in root.rglob("*") if path.is_file()]
    aggregate_bytes = sum(path.stat().st_size for path in files)
    if aggregate_bytes > cap:
        raise ValueError(
            f"Native export exceeds hard dataset byte cap: {aggregate_bytes} bytes > {cap} bytes"
        )
    if manifest.get("dataset_bytes") != aggregate_bytes:
        raise ValueError("Manifest dataset byte count does not match the export directory")

    try:
        from_date = datetime.strptime(manifest["from_date"], "%Y.%m.%d %H:%M:%S")
        to_date = datetime.strptime(manifest["to_date"], "%Y.%m.%d %H:%M:%S")
        chunk_days = int(manifest["chunk_days"])
    except (KeyError, TypeError, ValueError) as exc:
        raise ValueError("Native manifest must declare a valid export schedule") from exc
    if to_date <= from_date or chunk_days < 1:
        raise ValueError("Native manifest export schedule is invalid")
    expected_chunks = _native_expected_chunks(from_date, to_date, chunk_days)
    expected_by_dates = {(start.date(), end.date()): (start, end) for start, end in expected_chunks}

    csv_paths = sorted(root.rglob("*.csv"))
    symbols_with_rows = set()
    chunks_by_symbol: dict[str, set[tuple[datetime, datetime]]] = {symbol: set() for symbol in configured}
    total_rows = 0
    for csv_path in csv_paths:
        metadata_path = csv_path.with_name(csv_path.name + ".done.json")
        if not metadata_path.is_file():
            raise ValueError(f"Missing completion metadata for {csv_path.name}")
        metadata = json.loads(metadata_path.read_text(encoding="utf-8"))
        if metadata.get("schema_version") != 1 or metadata.get("feature_profile") != "mt5-native70":
            raise ValueError(f"Unsupported completion metadata for {csv_path.name}")
        if metadata.get("checksum_algorithm") != "fnv1a64":
            raise ValueError(f"Unsupported checksum algorithm for {csv_path.name}")
        filename = metadata.get("file")
        if filename != csv_path.name:
            raise ValueError(f"Completion metadata filename mismatch for {csv_path.name}")
        symbol = metadata.get("symbol")
        if symbol not in configured:
            raise ValueError(f"Chunk injects an unconfigured symbol: {symbol}")
        if metadata.get("tick_features") != "bar-bounded":
            raise ValueError(f"Chunk does not declare bar-bounded tick features: {csv_path.name}")
        if not isinstance(metadata.get("signature"), str) or not metadata["signature"]:
            raise ValueError(f"Chunk signature is missing: {csv_path.name}")
        timeframe = metadata.get("timeframe")
        if timeframe not in {
            "PERIOD_S1", "PERIOD_M1", "PERIOD_M2", "PERIOD_M3", "PERIOD_M4",
            "PERIOD_M5", "PERIOD_M6", "PERIOD_M10", "PERIOD_M12", "PERIOD_M15",
            "PERIOD_M20", "PERIOD_M30", "PERIOD_H1", "PERIOD_H2", "PERIOD_H3",
            "PERIOD_H4", "PERIOD_H6", "PERIOD_H8", "PERIOD_H12", "PERIOD_D1",
            "PERIOD_W1", "PERIOD_MN1",
        }:
            raise ValueError(f"Chunk timeframe is invalid: {csv_path.name}")
        filename_match = re.match(r"^.+_(PERIOD_[A-Z0-9]+)_(\d{8})_(\d{8})\.csv$", csv_path.name)
        if not filename_match or filename_match.group(1) != timeframe:
            raise ValueError(f"Chunk filename timeframe mismatch: {csv_path.name}")
        filename_dates = (
            datetime.strptime(filename_match.group(2), "%Y%m%d").date(),
            datetime.strptime(filename_match.group(3), "%Y%m%d").date(),
        )
        if filename_dates not in expected_by_dates:
            raise ValueError(f"Chunk is outside the declared schedule: {csv_path.name}")
        chunk_start, chunk_end = expected_by_dates[filename_dates]
        if "chunk_start" in metadata or "chunk_end" in metadata:
            if metadata.get("chunk_start") != chunk_start.strftime("%Y.%m.%d %H:%M:%S") or \
               metadata.get("chunk_end") != chunk_end.strftime("%Y.%m.%d %H:%M:%S"):
                raise ValueError(f"Chunk schedule metadata mismatch: {csv_path.name}")
        if (chunk_start, chunk_end) in chunks_by_symbol[symbol]:
            raise ValueError(f"Duplicate scheduled chunk for {symbol}: {csv_path.name}")
        chunks_by_symbol[symbol].add((chunk_start, chunk_end))
        if metadata.get("bytes") != csv_path.stat().st_size:
            raise ValueError(f"Chunk byte count mismatch for {csv_path.name}")
        checksum = 14695981039346656037
        with csv_path.open("rb") as handle:
            for block in iter(lambda: handle.read(1024 * 1024), b""):
                for byte in block:
                    checksum = ((checksum ^ byte) * 1099511628211) & 0xFFFFFFFFFFFFFFFF
        if f"{checksum:016X}" != metadata.get("checksum"):
            raise ValueError(f"Chunk checksum mismatch for {csv_path.name}")

        rows = 0
        previous_time = None
        with csv_path.open("r", encoding="utf-8", newline="") as handle:
            reader = csv.reader(handle)
            if next(reader, None) != NATIVE70_HEADER:
                raise ValueError(f"Native 70-feature schema mismatch for {csv_path.name}")
            for row in reader:
                if len(row) != len(NATIVE70_HEADER):
                    raise ValueError(f"Malformed CSV row in {csv_path.name} at row {rows + 2}")
                if row[0] != symbol or row[1] != metadata.get("timeframe"):
                    raise ValueError(f"Chunk identity mismatch in {csv_path.name}")
                timestamp = datetime.strptime(row[2], "%Y.%m.%d %H:%M:%S")
                if previous_time is not None and timestamp <= previous_time:
                    raise ValueError(f"Non-increasing timestamps in {csv_path.name}")
                previous_time = timestamp
                numeric = [float(value) for value in row[3:79]]
                if not all(math.isfinite(value) for value in numeric):
                    raise ValueError(f"Non-finite native value in {csv_path.name} at row {rows + 2}")
                open_, high, low, close = numeric[:4]
                if min(open_, high, low, close) <= 0.0:
                    raise ValueError(f"Invalid non-positive price in {csv_path.name} at row {rows + 2}")
                if high < max(open_, close, low) or low > min(open_, close, high):
                    raise ValueError(f"Invalid OHLC in {csv_path.name} at row {rows + 2}")
                if numeric[4] < 0:
                    raise ValueError(f"Negative volume in {csv_path.name} at row {rows + 2}")
                if int(row[8]) < 0:
                    raise ValueError(f"Missing historical spread in {csv_path.name}")
                family_id = int(row[79])
                asset_class = int(row[80])
                if (family_id, asset_class) != _native_symbol_classification(symbol):
                    raise ValueError(f"Invalid symbol classification in {csv_path.name} at row {rows + 2}")
                if not (chunk_start <= timestamp <= chunk_end):
                    raise ValueError(f"Row is outside its scheduled chunk in {csv_path.name} at row {rows + 2}")
                rows += 1
        if rows != metadata.get("rows") or rows == 0:
            raise ValueError(f"Chunk row count mismatch for {csv_path.name}")
        start = datetime.strptime(metadata["start"], "%Y.%m.%d %H:%M:%S")
        end = datetime.strptime(metadata["end"], "%Y.%m.%d %H:%M:%S")
        with csv_path.open("r", encoding="utf-8", newline="") as handle:
            reader = csv.reader(handle)
            next(reader, None)
            first = datetime.strptime(next(reader)[2], "%Y.%m.%d %H:%M:%S")
            last = first
            for row in reader:
                last = datetime.strptime(row[2], "%Y.%m.%d %H:%M:%S")
        if first != start or last != end:
            raise ValueError(f"Chunk timestamp bounds mismatch for {csv_path.name}")
        symbols_with_rows.add(symbol)
        total_rows += rows

    missing = set(manifest.get("symbols_missing", []))
    without_rows = set(manifest.get("symbols_without_rows", []))
    incomplete_value = manifest.get("symbols_incomplete")
    if not isinstance(incomplete_value, list):
        raise ValueError("Native manifest must declare symbols_incomplete")
    incomplete = set(incomplete_value)
    if not missing.issubset(configured) or not without_rows.issubset(configured) or not incomplete.issubset(configured):
        raise ValueError("Manifest contains an unconfigured missing symbol")
    if not incomplete.issubset(symbols_with_rows):
        raise ValueError("Manifest marks a symbol incomplete without verified rows")
    if set(configured) - symbols_with_rows != missing | without_rows:
        raise ValueError("Manifest missing-symbol accounting does not match verified chunks")
    if missing & without_rows or incomplete & (missing | without_rows):
        raise ValueError("Manifest symbol status classifications overlap")
    status = manifest.get("status")
    if status not in {"complete", "partial"}:
        raise ValueError("Invalid native export status")
    if status == "complete" and (missing or without_rows or incomplete or manifest.get("budget_limited")):
        raise ValueError("Incomplete native export cannot be marked complete")
    if status == "complete":
        expected_set = set(expected_chunks)
        for symbol in configured:
            if chunks_by_symbol[symbol] != expected_set:
                raise ValueError(f"Complete native export is missing scheduled chunks for {symbol}")
    return {
        "status": status,
        "aggregate_bytes": aggregate_bytes,
        "max_dataset_bytes": cap,
        "rows": total_rows,
        "chunks": len(csv_paths),
        "symbols_with_rows": [symbol for symbol in configured if symbol in symbols_with_rows],
        "symbols_missing": [symbol for symbol in configured if symbol in missing],
        "symbols_without_rows": [symbol for symbol in configured if symbol in without_rows],
        "symbols_incomplete": [symbol for symbol in configured if symbol in incomplete],
    }


def finalize_native_export(
    directory: str | Path,
    expected_symbols: Optional[Sequence[str]] = None,
    from_date: str | datetime = "2020.01.01 00:00:00",
    to_date: str | datetime | None = None,
    chunk_days: int = 90,
    max_dataset_bytes: int = NATIVE70_MAX_DATASET_BYTES,
) -> dict:
    root = Path(directory)
    if not root.is_dir():
        raise ValueError(f"Native export directory does not exist: {root}")
    configured = tuple(expected_symbols or NATIVE70_SYMBOLS)
    if not configured or len(set(configured)) != len(configured):
        raise ValueError("Configured symbol universe must be non-empty and unique")
    if not 0 < max_dataset_bytes <= NATIVE70_MAX_DATASET_BYTES:
        raise ValueError("Requested dataset byte cap exceeds the hard ceiling")
    temporary_files = [path for path in root.rglob("*") if path.is_file() and path.name.endswith(".tmp")]
    if temporary_files:
        raise ValueError(f"Refusing finalization with active temporary files: {temporary_files[0].name}")
    manifest_path = root / "manifest.json"
    previous_manifest = manifest_path.read_bytes() if manifest_path.is_file() else None
    if previous_manifest is not None:
        try:
            previous = json.loads(previous_manifest)
        except (UnicodeDecodeError, json.JSONDecodeError):
            previous = None
        if isinstance(previous, dict) and previous.get("status") == "complete":
            return verify_native_export(root, expected_symbols=configured, max_dataset_bytes=max_dataset_bytes)

    if to_date is None:
        raise ValueError("Native export finalization must declare to_date explicitly")
    if isinstance(from_date, str):
        from_date = datetime.strptime(from_date, "%Y.%m.%d %H:%M:%S")
    if isinstance(to_date, str):
        to_date = datetime.strptime(to_date, "%Y.%m.%d %H:%M:%S")
    if to_date <= from_date or chunk_days < 1:
        raise ValueError("Native export finalization schedule is invalid")
    base_bytes = sum(
        path.stat().st_size for path in root.rglob("*") if path.is_file() and path != manifest_path
    )
    chunks_this_run = [path.name for path in sorted(root.rglob("*.csv"))]
    symbols_with_rows = set()
    for csv_path in root.rglob("*.csv"):
        metadata_path = csv_path.with_name(csv_path.name + ".done.json")
        if not metadata_path.is_file():
            raise ValueError(f"Missing completion metadata for {csv_path.name}")
        symbols_with_rows.add(json.loads(metadata_path.read_text(encoding="utf-8"))["symbol"])
    manifest = {
        "schema_version": 1,
        "feature_profile": "mt5-native70",
        "sequence_length": 60,
        "feature_count": 70,
        "symbols_requested": list(configured),
        "symbols_missing": [],
        "symbols_incomplete": [symbol for symbol in configured if symbol in symbols_with_rows],
        "symbols_without_rows": [symbol for symbol in configured if symbol not in symbols_with_rows],
        "status": "partial",
        "budget_limited": False,
        "from_date": from_date.strftime("%Y.%m.%d %H:%M:%S"),
        "to_date": to_date.strftime("%Y.%m.%d %H:%M:%S"),
        "chunk_days": chunk_days,
        "max_dataset_bytes": max_dataset_bytes,
        "dataset_bytes": 0,
        "chunks_this_run": chunks_this_run,
    }
    for _ in range(8):
        payload = (json.dumps(manifest, indent=2) + "\n").encode("utf-8")
        total_bytes = base_bytes + len(payload)
        if total_bytes > max_dataset_bytes:
            raise ValueError("Native export finalization would exceed the hard dataset byte cap")
        if manifest["dataset_bytes"] == total_bytes:
            break
        manifest["dataset_bytes"] = total_bytes
    else:
        raise ValueError("Native manifest byte accounting did not converge")

    staging = root / "manifest.json.tmp"
    try:
        with staging.open("wb") as handle:
            handle.write(payload)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(staging, manifest_path)
        try:
            return verify_native_export(root, expected_symbols=configured, max_dataset_bytes=max_dataset_bytes)
        except Exception:
            if previous_manifest is None:
                manifest_path.unlink(missing_ok=True)
            else:
                rollback = root / "manifest.json.rollback.tmp"
                with rollback.open("wb") as handle:
                    handle.write(previous_manifest)
                    handle.flush()
                    os.fsync(handle.fileno())
                os.replace(rollback, manifest_path)
            raise
    except Exception:
        staging.unlink(missing_ok=True)
        raise


def iter_native_symbol_frames(
    directory: str | Path,
    expected_symbols: Optional[Sequence[str]] = None,
    max_ingest_bytes: int = 4_000_000_000,
) -> Iterable[pd.DataFrame]:
    if max_ingest_bytes <= 0:
        raise ValueError("Ingestion memory limit must be positive")
    root = Path(directory)
    if root.is_file():
        if root.name != "manifest.json":
            raise ValueError("Native training source must be an export directory or manifest.json")
        root = root.parent
    verify_native_export(root, expected_symbols=expected_symbols)
    chunks_by_symbol: dict[str, list[tuple[str, Path]]] = {}
    for csv_path in root.rglob("*.csv"):
        metadata_path = csv_path.with_name(csv_path.name + ".done.json")
        metadata = json.loads(metadata_path.read_text(encoding="utf-8"))
        chunks_by_symbol.setdefault(metadata["symbol"], []).append((metadata["start"], csv_path))

    for symbol in sorted(chunks_by_symbol):
        chunks = sorted(chunks_by_symbol[symbol])
        rows = sum(
            int(json.loads(path.with_name(path.name + ".done.json").read_text(encoding="utf-8"))["rows"])
            for _, path in chunks
        )
        estimated_bytes = rows * len(NATIVE70_HEADER) * 8 * 2
        if estimated_bytes > max_ingest_bytes:
            raise ValueError(
                f"Native ingestion memory preflight rejected {symbol}: estimated "
                f"{estimated_bytes} bytes exceeds {max_ingest_bytes} bytes"
            )
        frames = [
            pd.read_csv(path, usecols=NATIVE70_HEADER)
            for _, path in chunks
        ]
        yield pd.concat(frames, ignore_index=True)


def _timeframe_seconds(timeframe: str) -> Optional[float]:
    unit = timeframe.rsplit("_", 1)[-1]
    multipliers = {
        "S1": 1, "M1": 60, "M2": 120, "M3": 180, "M4": 240,
        "M5": 300, "M6": 360, "M10": 600, "M12": 720, "M15": 900,
        "M20": 1200, "M30": 1800, "H1": 3600, "H2": 7200,
        "H3": 10800, "H4": 14400, "H6": 21600, "H8": 28800,
        "H12": 43200, "D1": 86400, "W1": 604800, "MN1": 2592000,
    }
    return float(multipliers[unit]) if unit in multipliers else None


def _iter_history_groups(frame: pd.DataFrame):
    grouped = frame.sort_values(["symbol", "timeframe", "date"]).groupby(
        ["symbol", "timeframe"], sort=False
    )
    for _, symbol_frame in grouped:
        symbol_frame = symbol_frame.dropna(subset=["open", "high", "low", "close", "volume"]).copy()
        timestamps = pd.DatetimeIndex(symbol_frame["date"])
        deltas = np.diff(timestamps.astype("int64").to_numpy()) / 1e9
        positive = deltas[deltas > 0]
        expected = _timeframe_seconds(str(symbol_frame["timeframe"].iloc[0]))
        if expected is None:
            expected = float(np.median(positive)) if len(positive) else 1.0
        gap_threshold = max(expected * 1.5, expected + 1.0)
        breaks = np.flatnonzero(deltas > gap_threshold) + 1
        start = 0
        for end in [*breaks.tolist(), len(symbol_frame)]:
            yield symbol_frame.iloc[start:end]
            start = end


def _normalize_training_frame(
    df: pd.DataFrame,
    expected_feature_count: Optional[int],
) -> pd.DataFrame:
    frame = df.copy()
    if "date" not in frame.columns and "timestamp" in frame.columns:
        frame["date"] = frame["timestamp"]
    if "volume" not in frame.columns and "tick_volume" in frame.columns:
        frame["volume"] = frame["tick_volume"]
    required = {"date", "open", "high", "low", "close", "volume"}
    missing = required.difference(frame.columns)
    if missing:
        raise ValueError(f"Missing required columns: {sorted(missing)}")

    frame["date"] = pd.to_datetime(frame["date"])
    if "symbol" not in frame.columns:
        frame["symbol"] = "DEFAULT"
    if "timeframe" not in frame.columns:
        frame["timeframe"] = "PERIOD_UNKNOWN"
    if expected_feature_count == 70 and "spread" not in frame.columns:
        raise ValueError("Native 70-feature exports require the historical spread column")
    return frame


def build_dataset_splits(
    df: pd.DataFrame | Iterable[pd.DataFrame],
    seq_len: int = 60,
    k: float = 1.5,
    vertical_bars: int = 20,
    train_ratio: float = 0.70,
    val_ratio: float = 0.15,
    family_id: int = -1,
    asset_class: int = -1,
    expected_feature_count: Optional[int] = None,
    max_sequence_bytes: Optional[int] = None,
) -> Tuple[Tuple[np.ndarray, ...], Tuple[np.ndarray, ...], Tuple[np.ndarray, ...], float]:
    frames = [df] if isinstance(df, pd.DataFrame) else df
    sample_parts: List[Tuple[np.ndarray, ...]] = []
    annualization_candidates: List[float] = []
    sequence_bytes = 0

    for raw_frame in frames:
        frame = _normalize_training_frame(raw_frame, expected_feature_count)
        for symbol_df in _iter_history_groups(frame):
            if len(symbol_df) < seq_len + vertical_bars + 1:
                continue

            open_ = symbol_df["open"].to_numpy(dtype=np.float64)
            high = symbol_df["high"].to_numpy(dtype=np.float64)
            low = symbol_df["low"].to_numpy(dtype=np.float64)
            close = symbol_df["close"].to_numpy(dtype=np.float64)
            volume = symbol_df["volume"].to_numpy(dtype=np.float64)

            feature_cols = exported_feature_columns(symbol_df)
            if feature_cols:
                validate_exported_feature_schema(
                    feature_cols,
                    family_id=family_id,
                    asset_class=asset_class,
                    expected_feature_count=expected_feature_count,
                )
                features = symbol_df[feature_cols].to_numpy(dtype=np.float32)
                if expected_feature_count == 70 and not np.isfinite(features).all():
                    raise ValueError("Native export contains missing or non-finite native features")
                features = np.nan_to_num(features, nan=0.0, posinf=3.0, neginf=-3.0)
            else:
                if expected_feature_count is not None and expected_feature_count > get_feature_count(
                    family_id, asset_class
                ):
                    raise ValueError(
                        f"Deployment target requires {expected_feature_count} exported features; "
                        "raw OHLCV cannot reproduce native tick-derived features"
                    )
                features = build_feature_matrix(open_, high, low, close, volume, family_id=family_id, asset_class=asset_class)
                features = add_calendar_features(features, pd.DatetimeIndex(symbol_df["date"]))
                if expected_feature_count is not None and features.shape[1] != expected_feature_count:
                    raise ValueError(
                        f"Built {features.shape[1]} features; deployment target requires "
                        f"{expected_feature_count}"
                    )

            atr = compute_atr(high, low, close, 14)
            labels, label_end_bars = triple_barrier_labels_with_ends(
                close, high, low, atr, k=k, vertical_bars=vertical_bars
            )
            events = np.asarray(cusum_filter(close, threshold_multiplier=1.0, atr=atr), dtype=np.int32)
            sample_indices = events[
                (events >= seq_len - 1) & (events + vertical_bars < len(close))
            ]
            if len(sample_indices) < 48:
                continue

            weights = compute_uniqueness_weights(sample_indices, vertical_bars, len(close))
            spread = (
                symbol_df["spread"].to_numpy(dtype=np.float64)
                if expected_feature_count == 70
                else None
            )
            if spread is not None and (not np.isfinite(spread).all() or np.any(spread < 0)):
                raise ValueError("Native export contains missing or negative historical spread")
            returns = compute_forward_returns(
                close, sample_indices, holding_bars=vertical_bars, spread=spread
            )
            timestamps = symbol_df["date"].to_numpy()
            sample_label_end_bars = label_end_bars[sample_indices]
            X, y, w, r, ts, label_end_ts = prepare_sequences(
                features,
                labels,
                weights,
                returns,
                timestamps,
                seq_len=seq_len,
                sample_indices=sample_indices,
                label_end_indices=sample_label_end_bars,
            )
            if len(X) < 48:
                continue

            sequence_bytes += X.nbytes
            if max_sequence_bytes is not None and sequence_bytes > max_sequence_bytes:
                raise ValueError(
                    f"Training sequence memory preflight exceeded {max_sequence_bytes} bytes"
                )
            sample_parts.append((X, y, w, r, ts, label_end_ts))
            annualization_candidates.append(_estimate_annualization_factor(ts))

    if not sample_parts:
        raise ValueError("No usable symbol groups were found in the supplied OHLCV dataset.")

    columns = list(zip(*sample_parts))
    combined = tuple(np.concatenate(list(column), axis=0) for column in columns)
    train, val, test = _split_arrays(
        *combined,
        train_ratio=train_ratio,
        val_ratio=val_ratio,
    )

    annualization = float(np.median(annualization_candidates)) if annualization_candidates else 252.0
    return train, val, test, annualization


def _scale_splits(
    train: Tuple[np.ndarray, ...],
    val: Tuple[np.ndarray, ...],
    test: Tuple[np.ndarray, ...],
    scaler_output: Optional[str] = None,
) -> Tuple[Tuple[np.ndarray, ...], Tuple[np.ndarray, ...], Tuple[np.ndarray, ...], Optional[StandardScaler]]:
    X_tr, y_tr, w_tr, r_tr, ts_tr, end_ts_tr = train
    X_va, y_va, w_va, r_va, ts_va, end_ts_va = val
    X_te, y_te, w_te, r_te, ts_te, end_ts_te = test

    scaler = StandardScaler()
    n_train, _seq_len, n_features = X_tr.shape
    scaler.fit(X_tr.reshape(n_train * _seq_len, n_features))

    def transform(X: np.ndarray) -> np.ndarray:
        flat = X.reshape(len(X) * _seq_len, n_features)
        scaled = scaler.transform(flat)
        return scaled.reshape(len(X), _seq_len, n_features).astype(np.float32)

    if scaler_output:
        save_scaler_to_bin(scaler, scaler_output)

    return (
        (transform(X_tr), y_tr, w_tr, r_tr, ts_tr, end_ts_tr),
        (transform(X_va), y_va, w_va, r_va, ts_va, end_ts_va),
        (transform(X_te), y_te, w_te, r_te, ts_te, end_ts_te),
        scaler,
    )


def build_pipeline(
    csv_path: str,
    seq_len: int = 60,
    k: float = 1.5,
    vertical_bars: int = 20,
    train_ratio: float = 0.70,
    val_ratio: float = 0.15,
    batch_size: int = 64,
    scaler_output: Optional[str] = None,
    family_id: int = -1,
) -> Tuple[DataLoader, DataLoader, DataLoader, PipelineMetadata]:
    df = pd.read_csv(csv_path)
    train, val, test, annualization = build_dataset_splits(
        df,
        seq_len=seq_len,
        k=k,
        vertical_bars=vertical_bars,
        train_ratio=train_ratio,
        val_ratio=val_ratio,
        family_id=family_id,
    )
    train, val, test, _ = _scale_splits(train, val, test, scaler_output=scaler_output)

    train_loader = DataLoader(TradingDataset(*train[:4]), batch_size=batch_size, shuffle=True, drop_last=False)
    val_loader = DataLoader(TradingDataset(*val[:4]), batch_size=batch_size, shuffle=False, drop_last=False)
    test_loader = DataLoader(TradingDataset(*test[:4]), batch_size=batch_size, shuffle=False, drop_last=False)

    metadata = PipelineMetadata(
        seq_len=seq_len,
        n_features=train[0].shape[2],
        train_size=len(train[0]),
        val_size=len(val[0]),
        test_size=len(test[0]),
        annualization=annualization,
        scaler_path=scaler_output,
    )
    return train_loader, val_loader, test_loader, metadata


def build_scaled_dataset_splits(
    csv_path: str,
    seq_len: int = 60,
    k: float = 1.5,
    vertical_bars: int = 20,
    train_ratio: float = 0.70,
    val_ratio: float = 0.15,
    scaler_output: Optional[str] = None,
    family_id: int = -1,
    asset_class: int = -1,
) -> Tuple[Tuple[np.ndarray, ...], Tuple[np.ndarray, ...], Tuple[np.ndarray, ...], PipelineMetadata]:
    df = pd.read_csv(csv_path)
    train, val, test, annualization = build_dataset_splits(
        df,
        seq_len=seq_len,
        k=k,
        vertical_bars=vertical_bars,
        train_ratio=train_ratio,
        val_ratio=val_ratio,
        family_id=family_id,
        asset_class=asset_class,
    )
    train, val, test, _ = _scale_splits(train, val, test, scaler_output=scaler_output)
    metadata = PipelineMetadata(
        seq_len=seq_len,
        n_features=train[0].shape[2],
        train_size=len(train[0]),
        val_size=len(val[0]),
        test_size=len(test[0]),
        annualization=annualization,
        scaler_path=scaler_output,
    )
    return train, val, test, metadata


def build_symbol_sequences(
    df: pd.DataFrame,
    seq_len: int = 60,
    k: float = 1.5,
    vertical_bars: int = 20,
    train_ratio: float = 0.80,
    family_id: int = -1,
) -> Tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
    train, val, _test, _annualization = build_dataset_splits(
        df,
        seq_len=seq_len,
        k=k,
        vertical_bars=vertical_bars,
        train_ratio=train_ratio,
        val_ratio=max(0.05, (1.0 - train_ratio) * 0.5),
        family_id=family_id,
    )
    return train[0], train[1], val[0], val[1]


def main() -> None:
    import argparse

    parser = argparse.ArgumentParser(description="Verify or conservatively finalize a native70 MT5 export")
    parser.add_argument("directory")
    parser.add_argument("--finalize", action="store_true")
    parser.add_argument("--from-date", default="2020.01.01 00:00:00")
    parser.add_argument("--to-date")
    parser.add_argument("--chunk-days", type=int, default=90)
    args = parser.parse_args()
    if args.finalize:
        if args.to_date is None:
            parser.error("--to-date is required with --finalize")
        report = finalize_native_export(
            args.directory,
            from_date=args.from_date,
            to_date=args.to_date,
            chunk_days=args.chunk_days,
        )
    else:
        report = verify_native_export(args.directory)
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
