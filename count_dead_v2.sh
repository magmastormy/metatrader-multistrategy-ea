#!/bin/bash
# Single-pass dead-method detection using ripgrep.
# Usage: ./count_dead_v2.sh <file.mqh>
# Extracts candidate method names, then does ONE rg -f pass counting all occurrences.
# Methods with count == 1 (definition only) are dead.

FILE="$1"
ROOT="D:/TraeProjects/metatrader-multistrategy-ea"
PATTERNS="/tmp/dead_patterns.txt"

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

# Build patterns file, filtered
: > "$PATTERNS"
for name in $NAMES; do
  if echo " $EVENT_HANDLERS " | grep -q " $name "; then continue; fi
  if echo " $SKIP " | grep -q " $name "; then continue; fi
  if [ ${#name} -le 2 ]; then continue; fi
  echo "$name" >> "$PATTERNS"
done

echo "=== Single-pass dead-method scan: $FILE ==="
echo "Patterns: $(wc -l < "$PATTERNS")"

# Single rg pass: count occurrences of each pattern
COUNTS=$(rg -w -o -f "$PATTERNS" --glob="*.mqh" --glob="*.mq5" --glob="!MQHModelTrainer/**" --glob="!.git/**" "$ROOT" 2>/dev/null | sort | uniq -c | sort -rn)

DEAD_COUNT=0
while read -r count name; do
  if [ "$count" = "1" ]; then
    echo "DEAD (1 occurrence = definition only): $name"
    DEAD_COUNT=$((DEAD_COUNT+1))
  fi
done <<< "$COUNTS"

echo "Total dead candidates: $DEAD_COUNT"
rm -f "$PATTERNS"
