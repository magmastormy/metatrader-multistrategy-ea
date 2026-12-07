#!/usr/bin/env bash
# find_dead_code.sh — Fast dead-code detection using ripgrep
# Usage: ./find_dead_code.sh

ROOT="$(cd "$(dirname "$0")" && pwd)"
EXCLUDED="Dashboard|node_modules|\.venv-ea-dashboard|\.trae|MQHModelTrainer"

# Step 1: Collect all source files
mapfile -t FILES < <(find "$ROOT" -type f \( -name "*.mq5" -o -name "*.mqh" \) \
    ! -path "*/Dashboard/*" ! -path "*/node_modules/*" ! -path "*/.venv-ea-dashboard/*" \
    ! -path "*/.trae/*" ! -path "*/MQHModelTrainer/*" | sort)

echo "Scanning ${#FILES[@]} files..."

# Step 2: Extract all function/method names from definitions
# We use grep to find lines matching function definition patterns
# Output format: filename:lineno:classname::methodname or filename:lineno:methodname

CANDIDATES_FILE="$ROOT/.dead_code_candidates.txt"
> "$CANDIDATES_FILE"

for f in "${FILES[@]}"; do
    rel="${f#$ROOT/}"
    
    # Class method definitions: ReturnType Class::Method(args) {
    # We extract Class::Method and the line number
    grep -nE '^[[:space:]]*[A-Za-z_:]+[[:space:]]+[A-Za-z_]+::[A-Za-z_]+[[:space:]]*\(' "$f" 2>/dev/null | while IFS=: read -r lineno rest; do
        # Extract Class::Method
        method=$(echo "$rest" | grep -oE '[A-Za-z_]+::[A-Za-z_]+[[:space:]]*\(' | head -1 | sed 's/[[:space:]]*(//')
        if [ -n "$method" ]; then
            echo "$rel:$lineno:defn:$method" >> "$CANDIDATES_FILE"
        fi
    done
    
    # Class method declarations: ReturnType MethodName(args); (inside class, ends with ;)
    grep -nE '^[[:space:]]*(virtual|static|inline|extern|explicit)?[[:space:]]*[A-Za-z_:]+[[:space:]]+[A-Za-z_]+[[:space:]]*\([^)]*\)[[:space:]]*(const|override|final)?[[:space:]]*;' "$f" 2>/dev/null | while IFS=: read -r lineno rest; do
        # Extract method name (last word before the opening paren)
        method=$(echo "$rest" | grep -oE '[A-Za-z_]+[[:space:]]*\(' | head -1 | sed 's/[[:space:]]*(//')
        # Skip non-functions
        case "$method" in if|for|while|switch|return|sizeof|typeof|new|delete) continue;; esac
        echo "$rel:$lineno:decl:$method" >> "$CANDIDATES_FILE"
    done
    
    # Standalone function definitions: ReturnType functionName(args) {
    grep -nE '^[[:space:]]*(static|inline|extern)?[[:space:]]*[A-Za-z_:]+[[:space:]]+[A-Za-z_]+[[:space:]]*\([^)]*\)[[:space:]]*\{' "$f" 2>/dev/null | while IFS=: read -r lineno rest; do
        method=$(echo "$rest" | grep -oE '[A-Za-z_]+[[:space:]]*\(' | head -1 | sed 's/[[:space:]]*(//')
        case "$method" in if|for|while|switch|return|sizeof|typeof|new|delete) continue;; esac
        echo "$rel:$lineno:defn:$method" >> "$CANDIDATES_FILE"
    done
    
    # Standalone function declarations: ReturnType functionName(args);
    grep -nE '^[[:space:]]*(static|inline|extern)?[[:space:]]*[A-Za-z_:]+[[:space:]]+[A-Za-z_]+[[:space:]]*\([^)]*\)[[:space:]]*;' "$f" 2>/dev/null | while IFS=: read -r lineno rest; do
        method=$(echo "$rest" | grep -oE '[A-Za-z_]+[[:space:]]*\(' | head -1 | sed 's/[[:space:]]*(//')
        case "$method" in if|for|while|switch|return|sizeof|typeof|new|delete) continue;; esac
        echo "$rel:$lineno:decl:$method" >> "$CANDIDATES_FILE"
    done
done

# Deduplicate
sort -u "$CANDIDATES_FILE" -o "$CANDIDATES_FILE"

CANDIDATE_COUNT=$(wc -l < "$CANDIDATES_FILE")
echo "Found $CANDIDATE_COUNT unique candidates"

# Step 3: For each candidate, count external call sites
# Build a combined file list for rg
FILE_LIST=""
for f in "${FILES[@]}"; do
    FILE_LIST="$FILE_LIST $f"
done

DEAD_FILE="$ROOT/.dead_code_dead.txt"
> "$DEAD_FILE"

while IFS=: read -r rel lineno kind method; do
    # Count occurrences of method( across all source files
    # rg -c counts matching lines; we use -c to get count
    count=$(rg -c --no-heading "$method\(" $FILE_LIST 2>/dev/null | awk -F: '{sum+=$2} END {print sum+0}')
    
    # If count is 0 or 1 (just the definition itself), it's dead
    # But we need to be careful: count includes the definition line
    if [ "$count" -le 1 ]; then
        echo "$rel:$lineno:$kind:$method" >> "$DEAD_FILE"
    fi
done < "$CANDIDATES_FILE"

DEAD_COUNT=$(wc -l < "$DEAD_FILE")
echo ""
echo "=== DEAD CANDIDATES (zero external call sites): $DEAD_COUNT ==="
cat "$DEAD_FILE"
