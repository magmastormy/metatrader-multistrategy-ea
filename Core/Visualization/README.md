# Core/Visualization — Chart Drawing and Risk Dashboard

2 files. Chart object management and risk dashboard panel.

---

## Files

| File | Class | Purpose |
|------|-------|---------|
| `CChartDrawingManager.mqh` | `CChartDrawingManager` | Centralized chart drawing coordination across all strategies |
| `CRiskDashboardPanel.mqh` | `CRiskDashboardPanel` | Risk dashboard panel |

---

## Chart Drawing Manager

**Responsibilities:**
- Centralized chart drawing coordination (structure, SR, OB, FVG, etc.)
- Color scheme management with consistent professional palette
- Chart object limit enforcement (max 900 objects to prevent MT5's 1000 object limit)
- LRU cleanup strategy for stale objects (`maxObjectAge` reduced from 500 to 150, Batch 90)
- Coordinate validation (`ValidateTime`, `ValidatePrice`, `ValidateCoordinates`)
- Explicit RGB colors (no bitwise OR operations)
- Drawing diagnostics: `[DRAW-LEVELS]`, `[LEVEL-DETAILS]`, `[DRAW-RESULT]`

**Color palette:**
- ORDERBLOCK_BULL: 0x8787CC
- ORDERBLOCK_BEAR: 0xCC6B6B
- FVG_BULL: 0x6BAB8A
- FVG_BEAR: 0xCC786B
- LIQUIDITY: 0xCCBC6B
- STRUCTURE_BOS: 0xCC6BCC
- STRUCTURE_CHOCH: 0xCC986B

**Batch 90 fixes:** Hardcoded chart ID 0 → `m_chartID` from `ChartID()`; bypassed `CChartDrawingManager` → converted; added global object counter with tiered alerts (800/900/950); coordinate validation; explicit RGB; debug logging wrapped in `enableDebugMode`; per-strategy object limits; dirty-flag optimization.
