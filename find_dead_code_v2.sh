#!/usr/bin/env bash
# find_dead_code_v2.sh — Efficient dead-code detection using ripgrep
# Runs rg once per unique function name, not once per candidate.

ROOT="$(cd "$(dirname "$0")" && pwd)"

# Collect all source files
mapfile -t FILES < <(find "$ROOT" -type f \( -name "*.mq5" -o -name "*.mqh" \) \
    ! -path "*/Dashboard/*" ! -path "*/node_modules/*" ! -path "*/.venv-ea-dashboard/*" \
    ! -path "*/.trae/*" ! -path "*/MQHModelTrainer/*" | sort)

FILE_LIST=""
for f in "${FILES[@]}"; do
    FILE_LIST="$FILE_LIST $f"
done

echo "Scanning ${#FILES[@]} files..."

# Step 1: Extract all unique function/method names from definitions
# We collect: method_name -> list of "file:line:kind:class" definitions

declare -A DEFINITIONS  # method_name -> "file:line:kind:class|file:line:kind:class|..."

for f in "${FILES[@]}"; do
    rel="${f#$ROOT/}"
    
    # Class method definitions: ReturnType Class::Method(args) {
    while IFS=: read -r lineno rest; do
        class_method=$(echo "$rest" | grep -oE '[A-Za-z_]+::[A-Za-z_]+[[:space:]]*\(' | head -1 | sed 's/[[:space:]]*(//')
        if [ -n "$class_method" ]; then
            class=$(echo "$class_method" | cut -d: -f1)
            method=$(echo "$class_method" | cut -d: -f2)
            case "$method" in if|for|while|switch|return|sizeof|typeof|new|delete) continue;; esac
            key="$rel:$lineno:defn:$class"
            DEFINITIONS["$method"]="${DEFINITIONS[$method]:-}$key|"
        fi
    done < <(grep -nE '^[[:space:]]*[A-Za-z_:]+[[:space:]]+[A-Za-z_]+::[A-Za-z_]+[[:space:]]*\(' "$f" 2>/dev/null)
    
    # Class method declarations: ReturnType MethodName(args);
    while IFS=: read -r lineno rest; do
        method=$(echo "$rest" | grep -oE '[A-Za-z_]+[[:space:]]*\(' | head -1 | sed 's/[[:space:]]*(//')
        case "$method" in if|for|while|switch|return|sizeof|typeof|new|delete) continue;; esac
        key="$rel:$lineno:decl:"
        DEFINITIONS["$method"]="${DEFINITIONS[$method]:-}$key|"
    done < <(grep -nE '^[[:space:]]*(virtual|static|inline|extern|explicit)?[[:space:]]*[A-Za-z_:]+[[:space:]]+[A-Za-z_]+[[:space:]]*\([^)]*\)[[:space:]]*(const|override|final)?[[:space:]]*;' "$f" 2>/dev/null)
    
    # Standalone function definitions: ReturnType functionName(args) {
    while IFS=: read -r lineno rest; do
        method=$(echo "$rest" | grep -oE '[A-Za-z_]+[[:space:]]*\(' | head -1 | sed 's/[[:space:]]*(//')
        case "$method" in if|for|while|switch|return|sizeof|typeof|new|delete) continue;; esac
        key="$rel:$lineno:defn:"
        DEFINITIONS["$method"]="${DEFINITIONS[$method]:-}$key|"
    done < <(grep -nE '^[[:space:]]*(static|inline|extern)?[[:space:]]*[A-Za-z_:]+[[:space:]]+[A-Za-z_]+[[:space:]]*\([^)]*\)[[:space:]]*\{' "$f" 2>/dev/null)
    
    # Standalone function declarations: ReturnType functionName(args);
    while IFS=: read -r lineno rest; do
        method=$(echo "$rest" | grep -oE '[A-Za-z_]+[[:space:]]*\(' | head -1 | sed 's/[[:space:]]*(//')
        case "$method" in if|for|while|switch|return|sizeof|typeof|new|delete) continue;; esac
        key="$rel:$lineno:decl:"
        DEFINITIONS["$method"]="${DEFINITIONS[$method]:-}$key|"
    done < <(grep -nE '^[[:space:]]*(static|inline|extern)?[[:space:]]*[A-Za-z_:]+[[:space:]]+[A-Za-z_]+[[:space:]]*\([^)]*\)[[:space:]]*;' "$f" 2>/dev/null)
done

UNIQUE_COUNT=${#DEFINITIONS[@]}
echo "Found $UNIQUE_COUNT unique function/method names"

# Step 2: For each unique name, count total occurrences of name( across all files
DEAD_FILE="$ROOT/.dead_code_dead_v2.txt"
> "$DEAD_FILE"

i=0
for method in "${!DEFINITIONS[@]}"; do
    i=$((i+1))
    # Count lines containing method( across all source files
    count=$(rg -c --no-heading "$method\(" $FILE_LIST 2>/dev/null | awk -F: '{sum+=$2} END {print sum+0}')
    
    # If count <= 1, the function is defined but never (or barely) called
    # count==1 means only the definition line itself matches
    if [ "$count" -le 1 ]; then
        echo "$method: count=$count" >> "$DEAD_FILE"
        # Print definitions
        IFS='|' read -ra defs <<< "${DEFINITIONS[$method]}"
        for def in "${defs[@]}"; do
            [ -z "$def" ] && continue
            echo "  $def::$method" >> "$DEAD_FILE"
        done
    fi
    
    if [ $((i % 50)) -eq 0 ]; then
        echo "  Processed $i/$UNIQUE_COUNT..."
    fi
done

DEAD_COUNT=$(grep -c '^  ' "$DEAD_FILE" 2>/dev/null || echo 0)
echo ""
echo "=== DEAD CANDIDATES ==="
cat "$DEAD_FILE"
