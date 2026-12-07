import os, re

# Find all .mqh and .mq5 files
all_files = set()
for root, dirs, files in os.walk('.'):
    for f in files:
        if f.endswith('.mqh') or f.endswith('.mq5'):
            all_files.add(os.path.normpath(os.path.join(root, f)))

# Parse includes from a file
def get_includes(filepath):
    includes = []
    # Try UTF-8 first (most MQL5 source files are UTF-8)
    content = None
    for enc in ['utf-8', 'utf-16-le']:
        try:
            with open(filepath, 'r', encoding=enc, errors='ignore') as f:
                content = f.read()
            break
        except:
            continue
    if content is None:
        return includes
    for m in re.finditer(r'#include\s+["<]([^">]+)[">]', content):
        inc = m.group(1)
        inc = inc.replace('\\', '/')
        includes.append(inc)
    return includes

# Resolve include path
def resolve_include(inc_path, src_file):
    src_dir = os.path.dirname(src_file)
    candidate = os.path.normpath(os.path.join(src_dir, inc_path))
    if os.path.exists(candidate):
        return candidate
    candidate = os.path.normpath(os.path.join('.', inc_path))
    if os.path.exists(candidate):
        return candidate
    return None

# BFS from EAOrchestrator.mqh and root .mq5 files
root_files = ['./Core/Orchestration/EAOrchestrator.mqh', './MultiStrategyAutonomousEA.mq5', './MultiStrategyTestingEA.mq5']
visited = set()
queue = list(root_files)
while queue:
    f = queue.pop(0)
    f_norm = os.path.normpath(f)
    if f_norm in visited or f_norm not in all_files:
        continue
    visited.add(f_norm)
    for inc in get_includes(f):
        resolved = resolve_include(inc, f)
        if resolved:
            resolved_norm = os.path.normpath(resolved)
            if resolved_norm not in visited:
                queue.append(resolved_norm)

not_reachable = all_files - visited
print(f'Total files: {len(all_files)}')
print(f'Reachable from root: {len(visited)}')
print(f'NOT reachable (potentially dead): {len(not_reachable)}')
for f in sorted(not_reachable):
    try:
        size = os.path.getsize(f)
    except:
        size = 0
    print(f'  {f} ({size} bytes)')
