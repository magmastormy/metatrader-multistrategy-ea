#!/bin/bash
# Fast single-regex dead-method detection using ripgrep.
# Usage: ./count_dead_fast.sh <file.mqh>
# Extracts candidate method names, joins them into one regex, runs ONE rg pass,
# then counts occurrences per name in awk.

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

# Filter names
FILTERED=""
for name in $NAMES; do
  if echo " $EVENT_HANDLERS " | grep -q " $name "; then continue; fi
  if echo " $SKIP " | grep -q " $name "; then continue; fi
  if [ ${#name} -le 2 ]; then continue; fi
  FILTERED="$FILTERED $name"
done

echo "=== Fast dead-method scan: $FILE ==="
echo "Candidates: $(echo $FILTERED | wc -w)"

# Build regex: join with |
REGEX=$(echo $FILTERED | tr ' ' '|')

# Single rg pass: output matching word, one per line
rg -w -o "$REGEX" --glob="*.mqh" --glob="*.mq5" --glob="!MQHModelTrainer/**" --glob="!.git/**" "$ROOT" 2>/dev/null | sort | uniq -c | sort -rn | while read -r count name; do
  if [ "$count" = "1" ]; then
    echo "DEAD (1 occurrence = definition only): $name"
  fi
done

echo "Done."
