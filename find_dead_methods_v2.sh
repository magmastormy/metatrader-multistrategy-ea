#!/bin/bash
# Efficient single-pass dead-method detection for MQL5.
# Usage: ./find_dead_methods_v2.sh <file.mqh>
# Extracts candidate method names from the target file, then does ONE
# whole-repo grep to count word-bounded occurrences of each name.
# Names with total count == 1 (definition only) are dead candidates.

FILE="$1"
ROOT="D:/TraeProjects/metatrader-multistrategy-ea"
PATTERNS="/tmp/dead_method_patterns.txt"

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

# Build patterns file (one name per line), filtered
: > "$PATTERNS"
for name in $NAMES; do
  if echo " $EVENT_HANDLERS " | grep -q " $name "; then continue; fi
  if echo " $SKIP " | grep -q " $name "; then continue; fi
  if [ ${#name} -le 2 ]; then continue; fi
  echo "$name" >> "$PATTERNS"
done

echo "=== Dead-method scan (single-pass): $FILE ==="
echo "Candidate patterns: $(wc -l < "$PATTERNS")"

# Single whole-repo scan: count word-bounded occurrences of each candidate name
COUNTS=$(grep -r -w -o -f "$PATTERNS" --include="*.mqh" --include="*.mq5" \
  --exclude-dir=".git" --exclude-dir="MQHModelTrainer" "$ROOT" 2>/dev/null \
  | sort | uniq -c)

DEAD_COUNT=0
while read -r count name; do
  if [ "$count" = "1" ]; then
    echo "DEAD (1 ref = definition only): $name"
    DEAD_COUNT=$((DEAD_COUNT+1))
  fi
done <<< "$COUNTS"

# Also report names with zero occurrences (not even in the scan => only definition? no, definition is in target file which IS in repo)
# Those won't appear in COUNTS at all. Handle: names in PATTERNS not in COUNTS => count 0? But definition IS in target file in repo, so count>=1 always.
echo "Total dead candidates: $DEAD_COUNT"
rm -f "$PATTERNS"
