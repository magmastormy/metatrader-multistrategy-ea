#!/bin/bash
# Efficient dead-method detection using ripgrep (counts actual occurrences, not files)
# Usage: ./count_dead.sh <file.mqh>
# A method is dead if its name appears exactly once (definition only) across all .mqh/.mq5.

FILE="$1"
ROOT="D:/TraeProjects/metatrader-multistrategy-ea"

if [ -z "$FILE" ]; then
  echo "Usage: $0 <file.mqh>"
  exit 1
fi

EVENT_HANDLERS="OnInit OnDeinit OnTick OnTimer OnTradeTransaction OnTrade OnChartEvent OnBookEvent OnTesterInit OnTesterDeinit OnTesterPass OnTesterTick OnTesterCustom"
SKIP="ArrayInitialize ArrayResize ArraySize MathAbs MathMax MathMin Print PrintFormat StringFind StringFormat GetPointer AccountInfoDouble DoubleToString IntegerToString EnumToString StringGetCharacter StringTrimLeft StringTrimRight HistoryDealSelect PositionsTotal TerminalInfoInteger MQLInfoInteger Period"

# Extract candidate method names from target file
NAMES=$(grep -nE '^\s*(void|bool|int|double|string|datetime|ulong|long|uint|float|[A-Z][A-Za-z0-9_]*\*?|S[A-Za-z0-9_]*|ENUM_[A-Za-z0-9_]*)\s+[A-Za-z_][A-Za-z0-9_]*\s*\(' "$FILE" \
  | grep -vE '^\s*//' \
  | grep -vE '^\s*(if|for|while|switch)\s*\(' \
  | sed -E 's/.*\s([A-Za-z_][A-Za-z0-9_]*)\s*\(.*/\1/' \
  | sort -u)

echo "=== Dead-method scan (occurrence count): $FILE ==="
DEAD_COUNT=0
for name in $NAMES; do
  if echo " $EVENT_HANDLERS " | grep -q " $name "; then continue; fi
  if echo " $SKIP " | grep -q " $name "; then continue; fi
  if [ ${#name} -le 2 ]; then continue; fi

  COUNT=$(rg -w -o --glob="*.mqh" --glob="*.mq5" --glob="!MQHModelTrainer/**" --glob="!.git/**" "$name" "$ROOT" 2>/dev/null | wc -l)

  if [ "$COUNT" = "1" ]; then
    echo "DEAD (1 occurrence = definition only): $name"
    DEAD_COUNT=$((DEAD_COUNT+1))
  fi
done
echo "Total dead candidates: $DEAD_COUNT"
