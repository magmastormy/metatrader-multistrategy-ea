#!/bin/bash
# Dead-method detection for MQL5.
# Usage: ./find_dead_methods.sh <file.mqh>
# Extracts method names declared in the file, counts total word-boundary
# occurrences across all .mqh/.mq5 (excl. .git and MQHModelTrainer).
# Methods whose name appears ONLY on their definition line (count==1) are
# dead candidates. Excludes MQL5 event handlers and stdlib-ish names.

FILE="$1"
ROOT="D:/TraeProjects/metatrader-multistrategy-ea"

if [ -z "$FILE" ]; then
  echo "Usage: $0 <file.mqh>"
  exit 1
fi

EVENT_HANDLERS="OnInit OnDeinit OnTick OnTimer OnTradeTransaction OnTrade OnChartEvent OnBookEvent OnTesterInit OnTesterDeinit OnTesterPass OnTesterTick OnTesterCustom"
SKIP="ArrayInitialize ArrayResize ArraySize MathAbs MathMax MathMin Print PrintFormat StringFind StringFormat GetPointer AccountInfoDouble DoubleToString IntegerToString EnumToString StringGetCharacter StringTrimLeft StringTrimRight HistoryDealSelect PositionsTotal TerminalInfoInteger MQLInfoInteger Period"

NAMES=$(grep -nE '^\s*(void|bool|int|double|string|datetime|ulong|long|uint|float|[A-Z][A-Za-z0-9_]*\*?|S[A-Za-z0-9_]*|ENUM_[A-Za-z0-9_]*)\s+[A-Za-z_][A-Za-z0-9_]*\s*\(' "$FILE" \
  | grep -vE '^\s*//' \
  | grep -vE '^\s*(if|for|while|switch)\s*\(' \
  | sed -E 's/.*\s([A-Za-z_][A-Za-z0-9_]*)\s*\(.*/\1/' \
  | sort -u)

echo "=== Dead-method scan: $FILE ==="
DEAD_COUNT=0
for name in $NAMES; do
  if echo " $EVENT_HANDLERS " | grep -q " $name "; then continue; fi
  if echo " $SKIP " | grep -q " $name "; then continue; fi
  # skip single-char or all-lowercase noise
  if [ ${#name} -le 2 ]; then continue; fi

  COUNT=$(grep -r -o "\b$name\b" --include="*.mqh" --include="*.mq5" \
    --exclude-dir=".git" --exclude-dir="MQHModelTrainer" "$ROOT" 2>/dev/null | wc -l)

  if [ "$COUNT" = "1" ]; then
    echo "DEAD (1 ref = definition only): $name"
    DEAD_COUNT=$((DEAD_COUNT+1))
  fi
done
echo "Total dead candidates: $DEAD_COUNT"
