# Strategies/SMCFiles — Session Context (Kill Zones)

1 file. Session-based trading time windows for ICT strategies.

---

## Files

| File | Class | Purpose |
|------|-------|---------|
| `KillZones.mqh` | `CKillZones` | Session kill zone enforcement (Silver Bullet windows); DST evaluation on GMT with correct UTC transitions |

**Note:** `KillZones.mqh` broker-offset/DST staleness is a latent issue — the sole consumer discards the result.
