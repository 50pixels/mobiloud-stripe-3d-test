#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────
# Create Stripe test PaymentIntents that prefer a 3DS challenge, and
# keep track of which ones you have used.
#
#   export STRIPE_SECRET_KEY=sk_test_xxx
#   export STRIPE_PUBLISHABLE_KEY=pk_test_xxx
#
#   ./create-intent.sh --count 20   # mint a batch into intents.txt
#   ./create-intent.sh --next       # pop the next unused one, copy it
#   ./create-intent.sh --next --open
#   ./create-intent.sh --list       # show the pool and what is left
#   ./create-intent.sh              # one-off, not added to the pool
#
# Server-side confirm, for exercising the redirect flow without ever
# touching a raw card number:
#   ./create-intent.sh --confirm --return-url https://your.domain/return.html
#
# intents.txt is gitignored. Test-mode secrets are single-use and
# worthless once spent, but there is no reason to publish them.
# ─────────────────────────────────────────────────────────────────────
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
POOL="$HERE/intents.txt"

AMOUNT=1500
CURRENCY=eur
COUNT=0
NEXT=0
LIST=0
OPEN=0
CONFIRM=0
RETURN_URL=""
PM="pm_card_threeDSecure2Required"
STORE="${STORE_URL:-https://50pixels.github.io/mobiloud-stripe-3d-test/index.html}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --count)      COUNT="$2"; shift 2;;
    --next)       NEXT=1; shift;;
    --list)       LIST=1; shift;;
    --open)       OPEN=1; shift;;
    --amount)     AMOUNT="$2"; shift 2;;
    --currency)   CURRENCY="$2"; shift 2;;
    --confirm)    CONFIRM=1; shift;;
    --return-url) RETURN_URL="$2"; shift 2;;
    --pm)         PM="$2"; shift 2;;
    --store)      STORE="$2"; shift 2;;
    -h|--help)    sed -n '2,24p' "$0"; exit 0;;
    *) echo "unknown option: $1" >&2; exit 1;;
  esac
done

PK="${STRIPE_PUBLISHABLE_KEY:-}"

link(){  # $1 = client secret -> full URL if we have a pk, else the bare secret
  if [[ -n "$PK" ]]; then echo "${STORE}?pk=${PK}&cs=$1"; else echo "$1"; fi
}

copy(){ command -v pbcopy >/dev/null && printf '%s' "$1" | pbcopy && echo "  copied to clipboard" >&2; }

# ── --list ───────────────────────────────────────────────────────────
if [[ "$LIST" == "1" ]]; then
  [[ -f "$POOL" ]] || { echo "No pool yet. Run: ./create-intent.sh --count 20"; exit 0; }
  total=$(grep -c . "$POOL" || true)
  used=$(grep -c '^used' "$POOL" || true)
  echo "Pool: $POOL"
  echo "  $((total - used)) unused of $total"
  echo
  nl -ba "$POOL" | sed 's/^/  /'
  exit 0
fi

# ── --next ───────────────────────────────────────────────────────────
if [[ "$NEXT" == "1" ]]; then
  [[ -f "$POOL" ]] || { echo "No pool. Run: ./create-intent.sh --count 20" >&2; exit 1; }
  LINE=$(grep -n '^unused|' "$POOL" | head -1 || true)
  if [[ -z "$LINE" ]]; then
    echo "Pool exhausted. Mint more: ./create-intent.sh --count 20" >&2; exit 1
  fi
  N=${LINE%%:*}
  URL=${LINE#*unused|}
  # mark it used, portable in-place edit
  python3 - "$POOL" "$N" <<'PY'
import sys
p, n = sys.argv[1], int(sys.argv[2])
lines = open(p).read().splitlines()
lines[n-1] = lines[n-1].replace('unused|', 'used|', 1)
open(p, 'w').write('\n'.join(lines) + '\n')
PY
  REMAIN=$(grep -c '^unused|' "$POOL" || true)
  echo "Intent $N of the pool. $REMAIN unused remaining." >&2
  copy "$URL"
  echo "$URL"
  [[ "$OPEN" == "1" ]] && { echo "  opening…" >&2; open "$URL"; }
  cat >&2 <<'EOF'
  Card 4000 0000 0000 3220, any future expiry, any CVC.
EOF
  exit 0
fi

# ── everything below needs the secret key ────────────────────────────
: "${STRIPE_SECRET_KEY:?Set STRIPE_SECRET_KEY to your sk_test_… key}"
case "$STRIPE_SECRET_KEY" in
  sk_test_*) ;;
  sk_live_*) echo "REFUSING: that is a LIVE key. This script is test mode only." >&2; exit 1;;
  *) echo "That does not look like a Stripe secret key." >&2; exit 1;;
esac

mint(){  # echoes a client secret, or nothing on failure
  local resp
  resp=$(curl -s https://api.stripe.com/v1/payment_intents \
    -u "${STRIPE_SECRET_KEY}:" \
    -d amount="${AMOUNT}" \
    -d currency="${CURRENCY}" \
    -d "payment_method_types[]=card" \
    -d "payment_method_options[card][request_three_d_secure]=challenge")
  printf '%s' "$resp" | python3 -c '
import json,sys
d=json.load(sys.stdin)
if "client_secret" in d: print(d["client_secret"])
else: print("", file=sys.stdout); print(d.get("error",{}).get("message","unknown error"), file=sys.stderr)'
}

# ── --count : mint a batch into the pool ─────────────────────────────
if [[ "$COUNT" -gt 0 ]]; then
  [[ -n "$PK" ]] || echo "NOTE: STRIPE_PUBLISHABLE_KEY not set, storing bare secrets instead of URLs." >&2
  echo "Minting $COUNT intents at $((AMOUNT/100)) $CURRENCY, challenge preferred…" >&2
  ok=0; fail=0
  for i in $(seq 1 "$COUNT"); do
    CS="$(mint)"
    if [[ -n "$CS" ]]; then
      echo "unused|$(link "$CS")" >> "$POOL"
      ok=$((ok+1)); printf '\r  %d/%d' "$ok" "$COUNT" >&2
    else
      fail=$((fail+1))
    fi
  done
  echo >&2
  echo >&2
  echo "Added $ok to the pool${fail:+, $fail failed}." >&2
  echo "Pool: $POOL  ($(grep -c '^unused|' "$POOL" || true) unused)" >&2
  cat >&2 <<'EOF'

Use them one at a time:
  ./create-intent.sh --next          # copies the next unused link
  ./create-intent.sh --next --open   # ...and opens it
  ./create-intent.sh --list          # see what is left

Test cards:
  4000 0000 0000 3220   always challenge, then succeed  (primary)
  4000 0084 0000 1629   challenge, then decline
  4242 4242 4242 4242   no challenge (control)
EOF
  exit 0
fi

# ── single one-off ───────────────────────────────────────────────────
CS="$(mint)"
[[ -n "$CS" ]] || { echo "Failed to create the intent." >&2; exit 1; }
PI="${CS%%_secret_*}"

if [[ "$CONFIRM" == "1" ]]; then
  [[ -n "$RETURN_URL" ]] || { echo "--confirm needs --return-url" >&2; exit 1; }
  echo "Confirming server-side with ${PM}…" >&2
  RESP=$(curl -s "https://api.stripe.com/v1/payment_intents/${PI}/confirm" \
    -u "${STRIPE_SECRET_KEY}:" -d "payment_method=${PM}" \
    --data-urlencode "return_url=${RETURN_URL}")
  URL=$(printf '%s' "$RESP" | python3 -c '
import json,sys
na=(json.load(sys.stdin).get("next_action") or {})
print(((na.get("redirect_to_url") or {}).get("url")) or "")')
  if [[ -n "$URL" ]]; then
    echo >&2; echo "Challenge URL. Navigate the webview here TOP LEVEL, not in a frame:" >&2
    copy "$URL"; echo "$URL"
  else
    echo "No redirect_to_url. Frictionless, or already resolved." >&2
    printf '%s\n' "$RESP" | python3 -m json.tool >&2
  fi
  exit 0
fi

L="$(link "$CS")"
echo >&2; echo "PaymentIntent : $PI" >&2
copy "$L"
echo "$L"
[[ "$OPEN" == "1" ]] && { echo "  opening…" >&2; open "$L"; }
cat >&2 <<'EOF'

Test cards:
  4000 0000 0000 3220   always challenge, then succeed  (primary)
  4000 0084 0000 1629   challenge, then decline
  4242 4242 4242 4242   no challenge (control)
  Any future expiry, any CVC.

One intent = one attempt. For a matrix, use --count 20 then --next.
EOF
