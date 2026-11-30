# Core/Validation — Walk-Forward Validator

1 file.

---

## Files

| File | Class | Purpose |
|------|-------|---------|
| `CWalkForwardValidator.mqh` | `CWalkForwardValidator` | Walk-forward validation with ATR SL/TP |

---

## Methodology

- Entry at `open[i+1]` (next-bar open) — no look-ahead
- ATR-based stops: SL = `sl_atr × ATR`, TP = `tp_atr × ATR` (default 1.5 / 2.0 → 1.33 R:R)
- One open position per signal direction; flat between trades (cooldown)
- Cost applied per round-turn trade
- Look-ahead-safe label generation

**Note:** This is a standalone research tool — it does not gate the production EA and cannot prove a strategy will retain an edge live. See `Tools/walkforward/README.md` for the Python workhorse.
