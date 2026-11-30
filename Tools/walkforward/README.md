# Tools/walkforward — Walk-Forward Validation

A standalone, cost-aware walk-forward research tool for checking signals across time. Its reports can inform review, but it **does not gate the production EA** and cannot prove a strategy will retain an edge live.

---

## Two Implementations

| Form | File | Purpose |
|------|------|---------|
| Python | `run_wfo.py` | Workhorse — runs on any machine, reuses `TrainingDataExporter.mq5` CSV feed, verifiable offline |
| MQL5 | `WalkForwardTesterEA.mq5` + `Core/Validation/WalkForwardValidator.mqh` | Validates directly inside MT5 against the live broker's real history |

---

## Python Usage

```bash
# Generate synthetic multi-regime dataset:
python sample_data.py            # -> sample_wfo.csv

# Validate every signal column:
python run_wfo.py --input sample_wfo.csv --cost 1.5 --json wfo_report.json
```

`--cost` is round-trip cost in **basis points** (spread + commission + slippage):
- DERIV Vol 75/100: ~1.5–3.0 bps
- DERIV Crash/Boom: ~5–10 bps
- Forex majors London/NY: ~1.0–2.0 bps
- Forex exotics/SyntX: ~3–8 bps

---

## Methodology

| Principle | Implementation |
|-----------|---------------|
| Continuous simulation | Re-optimizes threshold on IS window; trade simulation runs continuously across IS→OOS boundaries (positions NOT reset — resetting invents bad trades) |
| Entry price | Next-bar open (`open[i+1]`), never signal bar close |
| Stops | ATR-based: SL = `sl_atr × ATR`, TP = `tp_atr × ATR` (default 1.5 / 2.0 → 1.33 R:R) |
| Position sizing | One open position per direction; flat between trades (cooldown) |
| Cost | Applied per round-turn trade |
| Look-ahead | Label generation builds prices first, then derives TP/SL labels from complete series |

---

## Screening Thresholds (not live EA controls)

| Threshold | Value | Meaning |
|-----------|-------|---------|
| OOS net profit | > 0 | Makes money on unseen data |
| Profit factor | ≥ 1.10 | |
| Walk-Forward Efficiency | ≥ 0.50 | `expectancy_OOS / expectancy_IS` |
| Robustness | ≥ 0.60 | Fraction of profitable OOS windows |
| OOS max drawdown | ≤ 35% | Survivable |

Verdicts: `REJECTED` (noise/overfit) or `CONDITIONAL` (borderline).

---

## Files

| File | Purpose |
|------|---------|
| `metrics.py` | Expectancy, profit factor, drawdown, WFE, robustness, `verdict()` |
| `simulator.py` | Cost-aware, look-ahead-safe trade simulator (ATR SL/TP) |
| `walkforward.py` | Rolling IS/OOS windowing + per-window threshold optimization |
| `dataio.py` | Load `TrainingDataExporter` CSV + plain OHLCV |
| `sample_data.py` | Realistic multi-regime synthetic generator (4 reference signals) |
| `run_wfo.py` | CLI entry point |
| `copy_raw.py` | Copy raw data |
| `inspect_full.py` / `inspect_raw.py` | Data inspection |
| `scan_signals.py` | Signal scanning |

**Pure standard library — Python 3.8+, no pip install required.**
