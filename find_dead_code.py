#!/usr/bin/env python3
"""Fast dead-code finder for MQL5. Line-by-line parsing, simple regexes."""

import os
import re
import sys

ROOT = os.path.dirname(os.path.abspath(__file__))
EXCLUDED_DIRS = {"Dashboard", "node_modules", ".venv-ea-dashboard", ".trae", "MQHModelTrainer"}

source_files = []
for dirpath, dirnames, filenames in os.walk(ROOT):
    dirnames[:] = [d for d in dirnames if d not in EXCLUDED_DIRS]
    for fn in filenames:
        if fn.endswith((".mq5", ".mqh")):
            source_files.append(os.path.join(dirpath, fn))

source_files.sort()

file_contents = {}
for f in source_files:
    try:
        with open(f, "r", encoding="utf-8", errors="replace") as fh:
            file_contents[f] = fh.read()
    except Exception as e:
        print(f"WARNING: could not read {f}: {e}", file=sys.stderr)

# Class method definition: ReturnType Class::Method(args) {
defn_re = re.compile(
    r'^[\s]*([\w\[\]:&*\s<>]+?)\s+(\w+)::(\w+)\s*\(([^)]*)\)\s*[\{;]?',
    re.MULTILINE
)

# Class method declaration: ReturnType MethodName(args);
decl_re = re.compile(
    r'^[\s]*(?:(?:virtual|static|inline|extern|explicit)\s+)*'
    r'([\w\[\]:&*\s<>]+?)\s+(\w+)\s*\(([^)]*)\)\s*'
    r'(?:const\s*)?(?:override\s*)?(?:final\s*)?;',
    re.MULTILINE
)

# Standalone function definition: ReturnType functionName(args) {
standalone_defn_re = re.compile(
    r'^[\s]*(?:(?:static|inline|extern)\s+)*'
    r'([\w\[\]:&*\s<>]+?)\s+(\w+)\s*\(([^)]*)\)\s*\{',
    re.MULTILINE
)

# Standalone function declaration: ReturnType functionName(args);
standalone_decl_re = re.compile(
    r'^[\s]*(?:(?:static|inline|extern)\s+)*'
    r'([\w\[\]:&*\s<>]+?)\s+(\w+)\s*\(([^)]*)\)\s*;',
    re.MULTILINE
)

NON_FUNCTIONS = {'if', 'for', 'while', 'switch', 'return', 'sizeof', 'typeof',
                 'new', 'delete', 'assert', 'Print', 'Comment', 'Alert', 'PlaySound'}

candidates = []

for f in source_files:
    content = file_contents[f]

    for regex, kind, name_group in [
        (defn_re, 'defn', 3),      # Class::Method -> name is group 3
        (decl_re, 'decl', 2),      # MethodName -> name is group 2
        (standalone_defn_re, 'defn', 2),
        (standalone_decl_re, 'decl', 2),
    ]:
        for m in regex.finditer(content):
            start = m.start()
            line_no = content[:start].count('\n') + 1
            name = m.group(name_group)
            if name in NON_FUNCTIONS:
                continue
            class_name = m.group(2) if name_group == 3 else None
            candidates.append({
                'file': f, 'line': line_no, 'name': name,
                'class': class_name, 'kind': kind
            })

seen = set()
unique = []
for c in candidates:
    key = (c['file'], c['name'], c['kind'])
    if key not in seen:
        seen.add(key)
        unique.append(c)

print(f"Files: {len(source_files)}, candidates: {len(unique)}\n")

dead = []
for c in unique:
    name = c['name']
    class_name = c['class']

    call_patterns = [re.escape(name) + r'\s*\(']
    if class_name:
        call_patterns.append(re.escape(class_name) + r'::' + re.escape(name) + r'\s*\(')

    total_calls = 0
    for f, content in file_contents.items():
        for pat in call_patterns:
            for m in re.finditer(pat, content):
                start = m.start()
                line_no = content[:start].count('\n') + 1
                if f == c['file'] and line_no == c['line']:
                    continue
                total_calls += 1

    if total_calls == 0:
        dead.append(c)

print(f"=== DEAD CANDIDATES (zero external call sites): {len(dead)} ===\n")
for c in dead:
    rel = os.path.relpath(c['file'], ROOT)
    cls = f"{c['class']}::" if c['class'] else ""
    print(f"  {rel}:{c['line']}  {c['kind']}  {cls}{c['name']}()")
