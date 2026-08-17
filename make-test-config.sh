#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────
# Build a Canvas test configuration that points at the 3DS test store.
#
# Rather than inventing a config from scratch (schemas drift, and an
# invalid file just takes the app to an error screen), this clones a
# REAL configuration and rewrites only the URLs. That way the schema is
# always correct, and you can clone the affected app's config to test
# whether the failure follows that setup.
#
#   ./make-test-config.sh --base <configID> --url https://your.domain/index.html
#   ./make-test-config.sh --base <affectedID> --url https://your.domain/index.html \
#                         --name affected-clone
#   ./make-test-config.sh --base <configID> --url ... --keep-injection
#
# Writes to $OPS_WORKSPACE/local-configs/<name>/config.json and prints
# the ops-sim command to run it.
# ─────────────────────────────────────────────────────────────────────
set -euo pipefail

BASE=""; URL=""; NAME="3ds-test"; KEEP_INJECTION=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --base)           BASE="$2"; shift 2;;
    --url)            URL="$2"; shift 2;;
    --name)           NAME="$2"; shift 2;;
    --keep-injection) KEEP_INJECTION=1; shift;;
    -h|--help)        sed -n '2,20p' "$0"; exit 0;;
    *) echo "unknown option: $1" >&2; exit 1;;
  esac
done

[[ -n "$BASE" ]] || { echo "Need --base <configID>. Find one with:
  python3 \$OPS/ops-sim/bin/find_customer.py <website>" >&2; exit 1; }
[[ -n "$URL"  ]] || { echo "Need --url <https://your.domain/index.html>" >&2; exit 1; }

# Locate the ops kit and its paths.
OPS="$(cd "$(dirname "$(find ~/.claude "${CLAUDE_PLUGIN_ROOT:-/nonexistent}" \
      -name opsenv.sh -path '*/ops-setup/bin/*' 2>/dev/null | head -1)")/../.." && pwd)"
[[ -n "$OPS" ]] || { echo "ops kit not found. Run ops-setup first." >&2; exit 1; }
eval "$(bash "$OPS/ops-setup/bin/opsenv.sh" export)"
[[ -n "${OPS_CONFIGS_REPO:-}" ]] || { echo "OPS_CONFIGS_REPO empty. Run doctor.sh" >&2; exit 1; }

SRC="$OPS_CONFIGS_REPO/api/config/$BASE/$BASE"
[[ -f "$SRC" ]] || { echo "No configuration at $SRC" >&2; exit 1; }

DEST_DIR="$OPS_WORKSPACE/local-configs/$NAME"
mkdir -p "$DEST_DIR"

KEEP="$KEEP_INJECTION" TARGET="$URL" python3 - "$SRC" "$DEST_DIR/config.json" <<'PY'
import json, os, sys, re

src, dest = sys.argv[1], sys.argv[2]
target = os.environ['TARGET']
keep   = os.environ['KEEP'] == '1'

cfg = json.load(open(src))
changed = []

def looks_like_url(v):
    return isinstance(v, str) and re.match(r'^https?://', v)

# Rewrite every http(s) URL in the config to the test store. Blunt on
# purpose: we want every tab, the home screen and any start URL landing
# on the harness, whatever this particular schema calls them.
def walk(node, path=''):
    if isinstance(node, dict):
        for k, v in list(node.items()):
            p = f'{path}.{k}' if path else k
            if looks_like_url(v):
                # Leave the configuration-fetch URL alone, ops-sim manages it.
                if 'config' in k.lower() and 'url' in k.lower():
                    continue
                node[k] = target
                changed.append(p)
            else:
                walk(v, p)
    elif isinstance(node, list):
        for i, v in enumerate(node):
            p = f'{path}[{i}]'
            if looks_like_url(v):
                node[i] = target
                changed.append(p)
            else:
                walk(v, p)

walk(cfg)

# Injected code is the single most common cause of app-only bugs, so the
# clean baseline runs without it. --keep-injection preserves it when you
# specifically want to test whether it is the culprit.
if not keep:
    for k in list(cfg.keys()):
        if k.lower().replace('_', '') in ('codeinjecting', 'codeinjection', 'injectedcode'):
            cfg[k] = [] if isinstance(cfg[k], list) else ('' if isinstance(cfg[k], str) else {})
            changed.append(f'{k} (CLEARED)')

json.dump(cfg, open(dest, 'w'), indent=2)

print(f'Rewrote {len(changed)} field(s):')
for c in changed[:40]:
    print('  ', c)
if len(changed) > 40:
    print(f'   … and {len(changed)-40} more')
PY

python3 -c "import json,sys; json.load(open(sys.argv[1]))" "$DEST_DIR/config.json" \
  && echo "JSON valid"

cat <<EOF

Base configuration : $BASE
Test store URL     : $URL
Injected code      : $([[ "$KEEP_INJECTION" == "1" ]] && echo "kept" || echo "cleared")
Written to         : $DEST_DIR/config.json

Run it:
  bash "\$OPS/ops-sim/bin/ops_run_app.sh" --config "$DEST_DIR/config.json"

Fresh state (clears cookies and any remembered configuration choice):
  bash "\$OPS/ops-sim/bin/ops_run_app.sh" --config "$DEST_DIR/config.json" --fresh

This is a local copy. Nothing here reaches any customer.
EOF
