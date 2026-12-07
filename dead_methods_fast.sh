#!/bin/bash
# Fast dead-method detection: single rg pass with alternation regex.
# Usage: ./dead_methods_fast.sh <file.mqh>
# Prints methods whose name occurs exactly once (definition only).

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

# Filter and build regex
FILTERED=""
for name in $NAMES; do
  if echo " $EVENT_HANDLERS " | grep -q " $name "; then continue; fi
  if echo " $SKIP " | grep -q " $name "; then continue; fi
  if [ ${#name} -le 2 ]; then continue; fi
  FILTERED="$FILTERED|$name"
done
REGEX=$(echo "$FILTERED" | sed 's/^|//')

echo "=== Fast dead-method scan: $FILE ==="
echo "Candidates: $(echo $FILTERED | tr '|' '\n' | wc -l)"

# Single rg pass, count per name, print dead ones (count==1)
rg -w -o "$REGEX" --glob="*.mqh" --glob="*.mq5" --glob="!MQHModelTrainer/**" --glob="!.git/**" "$ROOT" 2>/dev/null | \
  awk -F: '{counts[$NF]++} END {for(n in counts) if(counts[n]==1) print "DEAD (1 occurrence): " n}'

echo "Done."
