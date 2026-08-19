#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────
# Walks the TEST-PLAN.md matrix one test at a time: launches the right
# configuration, mints a fresh payment intent, tells you what to do,
# then records the result with the conditions attached.
#
#   ./run-tests.sh                 # start or resume
#   ./run-tests.sh --only T6       # run one test
#   ./run-tests.sh --from T9       # run T9 onward
#   ./run-tests.sh --list          # show the matrix
#   ./run-tests.sh --report        # print results so far
#
# Results append to results.md, which is gitignored. A result without
# recorded conditions is not a result, so it captures device, iOS
# version and config source on every row.
# ─────────────────────────────────────────────────────────────────────
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
RESULTS="$HERE/results.md"
STORE="${STORE_URL:-https://50pixels.github.io/mobiloud-stripe-3d-test/index.html}"

ONLY=""; FROM=""; ACTION="run"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --only)   ONLY="$2"; shift 2;;
    --from)   FROM="$2"; shift 2;;
    --list)   ACTION="list"; shift;;
    --report) ACTION="report"; shift;;
    --store)  STORE="$2"; shift 2;;
    -h|--help) sed -n '2,18p' "$0"; exit 0;;
    *) echo "unknown option: $1" >&2; exit 1;;
  esac
done

b(){ printf '\033[1m%s\033[0m\n' "$*"; }
dim(){ printf '\033[2m%s\033[0m\n' "$*"; }
rule(){ printf '\033[2m%s\033[0m\n' "────────────────────────────────────────────────────────────"; }

# ── the matrix: id | config | mode | container | what to do ──────────
# config: -=none  clean  subject  subject-inject  clean-forced
TESTS=(
"T0|-|all three|desktop Chrome|Run all three modes in desktop Chrome. All must pass. If any fail, STOP: the harness is wrong."
"T1|-|iframe|Sim Safari, tracking prevention ON|Open Safari IN THE SIMULATOR. Paste the link. Default privacy settings."
"T2|-|iframe|Sim Safari, tracking prevention OFF|Simulator Settings > Safari > Prevent Cross-Site Tracking = OFF. Repeat T1."
"T3|clean|iframe|app|Check the Environment panel says 'MobiLoud app: yes' and 'iOS WKWebView' BEFORE paying. This vs T1 is the headline comparison."
"T4|clean|redirect|app|Same as T3 but pick Top-level redirect."
"T5|clean|stripe|app|Same as T3 but pick Stripe default."
"T6|clean|iframe|app + background|Start the payment. When the challenge appears, DO NOT complete it. Press Cmd+Shift+H, wait 10s, return, THEN complete. Watch for a page reload."
"T7|clean|redirect|app + background|Same interruption as T6, in redirect mode."
"T8|clean|iframe|app + background late|Complete the challenge, then background IMMEDIATELY, before the result lands. Try 2-3 times, the timing is tight."
"T9|subject|iframe|app|The affected app's wrapper settings, injected code stripped."
"T10|subject|redirect|app|Same config, redirect mode."
"T11|subject-inject|iframe|app|Same config WITH their injected code restored."
"T12|clean-forced|iframe|app|POSITIVE CONTROL. The payment domain has been forced out of the app. Expect the log to stop after 'Iframe src set' and hit 'NO postMessage after 90s'. That log line is the fingerprint."
"T13|-|n/a|code grep|Automated below. Nothing to do in the Simulator."
"T14|clean|iframe|app|Cookie audit. Run a payment, then compare document.cookie on the store page vs the return page, and read the Cookie header on the result POST."
)

field(){ echo "$1" | cut -d'|' -f"$2"; }

if [[ "$ACTION" == "list" ]]; then
  b "Test matrix"; rule
  for t in "${TESTS[@]}"; do
    printf '  %-4s %-14s %-11s %s\n' "$(field "$t" 1)" "$(field "$t" 2)" \
      "$(field "$t" 3)" "$(field "$t" 4)"
  done
  exit 0
fi

if [[ "$ACTION" == "report" ]]; then
  [[ -f "$RESULTS" ]] && cat "$RESULTS" || echo "No results yet."
  exit 0
fi

# ── environment ──────────────────────────────────────────────────────
OPS="$(cd "$(dirname "$(find ~/.claude "${CLAUDE_PLUGIN_ROOT:-/nonexistent}" \
  -name opsenv.sh -path '*/ops-setup/bin/*' 2>/dev/null | head -1)")/../.." 2>/dev/null && pwd)"
if [[ -n "$OPS" ]]; then
  eval "$(bash "$OPS/ops-setup/bin/opsenv.sh" export 2>/dev/null)" || true
else
  echo "WARNING: ops kit not found. App tests cannot launch automatically." >&2
fi

DEVICE="$(xcrun simctl list devices booted 2>/dev/null \
  | sed -n 's/^ *\(.*\) (\([A-F0-9-]*\)) (Booted).*/\1/p' | head -1)"
DEVICE="${DEVICE:-unknown device}"
IOSVER="$(xcrun simctl list runtimes 2>/dev/null \
  | sed -n 's/.*iOS \([0-9.]*\).*/\1/p' | tail -1)"
IOSVER="${IOSVER:-unknown}"

[[ -f "$RESULTS" ]] || cat > "$RESULTS" <<EOF
# 3DS webview test results

Started $(date '+%Y-%m-%d %H:%M')
Store: $STORE

| ID | Config | Mode | Container | Result | Device / iOS | Log signature / notes |
|---|---|---|---|---|---|---|
EOF

cfg_path(){
  case "$1" in
    clean)          echo "$OPS_WORKSPACE/local-configs/3ds-clean/config.json";;
    subject)        echo "$OPS_WORKSPACE/local-configs/3ds-subject/config.json";;
    subject-inject) echo "$OPS_WORKSPACE/local-configs/3ds-subject-inject/config.json";;
    clean-forced)   echo "$OPS_WORKSPACE/local-configs/3ds-clean/config.json";;
    *) echo "";;
  esac
}

started=0
for t in "${TESTS[@]}"; do
  ID=$(field "$t" 1); CFG=$(field "$t" 2); MODE=$(field "$t" 3)
  CONT=$(field "$t" 4); DESC=$(field "$t" 5)

  [[ -n "$ONLY" && "$ONLY" != "$ID" ]] && continue
  if [[ -n "$FROM" && "$started" == "0" ]]; then
    [[ "$FROM" == "$ID" ]] && started=1 || continue
  fi
  # Skip anything already recorded, unless explicitly asked for.
  if [[ -z "$ONLY" ]] && grep -q "^| $ID |" "$RESULTS" 2>/dev/null; then
    dim "$ID already recorded, skipping. Use --only $ID to redo it."
    continue
  fi

  echo; rule; b "$ID   $CONT   mode: $MODE"; rule
  echo "$DESC" | fold -s -w 72 | sed 's/^/  /'
  echo

  # T13 runs itself.
  if [[ "$ID" == "T13" ]]; then
    b "  app-bound domains check"
    if [[ -n "${OPS_CANVAS_REPO:-}" ]] && grep -rn \
        "WKAppBoundDomains\|limitsNavigationsToAppBoundDomains" \
        "$OPS_CANVAS_REPO" 2>/dev/null | head -5; then
      RES="SET - investigate"
    else
      RES="not set - ruled out"
      echo "  not set anywhere, ruled out"
    fi
    printf '| %s | - | n/a | code grep | %s | %s / %s |  |\n' \
      "$ID" "$RES" "$DEVICE" "$IOSVER" >> "$RESULTS"
    continue
  fi

  # T12 needs the forced rule in place.
  if [[ "$ID" == "T12" ]]; then
    b "  Add the payment domain to the external-URL rules first:"
    echo "    open \"$(cfg_path clean)\""
    echo "    add  hooks\\.stripe\\.com  to regex_social_login"
    read -r -p "  Done? [enter] " _
    python3 -c "import json,sys; json.load(open(sys.argv[1]))" "$(cfg_path clean)" \
      && echo "  JSON valid" || { echo "  INVALID JSON, fix it first"; continue; }
  fi

  # Launch the app for app-based tests.
  P="$(cfg_path "$CFG")"
  if [[ -n "$P" && "$CONT" == app* ]]; then
    if [[ -f "$P" ]]; then
      b "  launching $CFG (--fresh)"
      bash "$OPS/ops-sim/bin/ops_run_app.sh" --config "$P" --fresh \
        || echo "  launch failed, see the output above"
    else
      echo "  MISSING: $P"
      echo "  create it with make-test-config.sh, see TEST-PLAN.md"
      read -r -p "  skip this test? [enter to skip] " _; continue
    fi
  fi

  # Draw the next unused intent from the pool. Falls back to minting one.
  OUT=""
  if [[ -s "$HERE/intents.txt" ]] && grep -q '^unused|' "$HERE/intents.txt" 2>/dev/null; then
    OUT="$(STORE_URL="$STORE" bash "$HERE/create-intent.sh" --next 2>/dev/null | tail -1)"
    LEFT="$(grep -c '^unused|' "$HERE/intents.txt" || true)"
    [[ -n "$OUT" ]] && b "  intent from the pool ($LEFT left)"
  elif [[ -n "${STRIPE_SECRET_KEY:-}" ]]; then
    b "  pool empty, minting one"
    OUT="$(STORE_URL="$STORE" bash "$HERE/create-intent.sh" 2>/dev/null | tail -1)"
  else
    dim "  no intent pool. Run: ./create-intent.sh --count 20"
  fi
  if [[ -n "$OUT" ]]; then
    command -v pbcopy >/dev/null && printf '%s' "$OUT" | pbcopy
    echo "  on your clipboard: ${OUT:0:64}…"
  fi

  echo
  dim "  Inspector: Safari > Develop > Simulator > the page. TICK PRESERVE LOG."
  echo
  read -r -p "  Result  [p]ass / [f]ail / [s]kip : " R
  case "$R" in
    p|P) RES="PASS";; f|F) RES="**FAIL**";; *) dim "  skipped"; continue;;
  esac
  read -r -p "  Log signature or notes: " NOTE

  printf '| %s | %s | %s | %s | %s | %s / %s | %s |\n' \
    "$ID" "$CFG" "$MODE" "$CONT" "$RES" "$DEVICE" "$IOSVER" "${NOTE//|/\\|}" >> "$RESULTS"
  b "  recorded"

  if [[ "$ID" == "T12" ]]; then
    echo; b "  REMOVE the forced rule from the clean config now."
    read -r -p "  Done? [enter] " _
  fi
done

echo; rule; b "Results so far"; rule
cat "$RESULTS"
echo
dim "Full plan and decision tree: TEST-PLAN.md"
