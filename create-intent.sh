#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────
# Create a Stripe test PaymentIntent that prefers a 3DS challenge.
# No backend, no server, just curl. Prints the client secret to paste
# into the test store page.
#
#   export STRIPE_SECRET_KEY=sk_test_xxx
#   export STRIPE_PUBLISHABLE_KEY=pk_test_xxx     # needed for --open
#
#   ./create-intent.sh              # print the secret, copy it to the clipboard
#   ./create-intent.sh --open       # ...and open the store with it prefilled
#   ./create-intent.sh --count 5    # pre-generate a batch of links
#   ./create-intent.sh --amount 500 --currency gbp
#
# Also supports confirming server-side, which is how you exercise the
# redirect flow without ever touching a raw card number:
#
#   ./create-intent.sh --confirm --return-url https://your.domain/return.html
# ─────────────────────────────────────────────────────────────────────
set -euo pipefail

AMOUNT=1500
CURRENCY=eur
CONFIRM=0
RETURN_URL=""
PM="pm_card_threeDSecure2Required"
OPEN=0
COUNT=1
STORE="${STORE_URL:-https://50pixels.github.io/mobiloud-stripe-3d-test/index.html}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --amount)     AMOUNT="$2"; shift 2;;
    --currency)   CURRENCY="$2"; shift 2;;
    --confirm)    CONFIRM=1; shift;;
    --return-url) RETURN_URL="$2"; shift 2;;
    --pm)         PM="$2"; shift 2;;
    --open)       OPEN=1; shift;;
    --count)      COUNT="$2"; shift 2;;
    --store)      STORE="$2"; shift 2;;
    -h|--help)    sed -n '2,24p' "$0"; exit 0;;
    *) echo "unknown option: $1" >&2; exit 1;;
  esac
done

: "${STRIPE_SECRET_KEY:?Set STRIPE_SECRET_KEY to your sk_test_… key}"

case "$STRIPE_SECRET_KEY" in
  sk_test_*) ;;
  sk_live_*) echo "REFUSING: that is a LIVE key. This script is for test mode." >&2; exit 1;;
  *) echo "That does not look like a Stripe secret key." >&2; exit 1;;
esac

echo "Creating PaymentIntent: ${AMOUNT} ${CURRENCY}, 3DS challenge preferred…" >&2

RESP=$(curl -s https://api.stripe.com/v1/payment_intents \
  -u "${STRIPE_SECRET_KEY}:" \
  -d amount="${AMOUNT}" \
  -d currency="${CURRENCY}" \
  -d "payment_method_types[]=card" \
  -d "payment_method_options[card][request_three_d_secure]=challenge")

PI=$(printf '%s' "$RESP" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("id",""))')
CS=$(printf '%s' "$RESP" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("client_secret",""))')

if [[ -z "$CS" ]]; then
  echo "Failed. Stripe said:" >&2
  printf '%s\n' "$RESP" | python3 -m json.tool >&2
  exit 1
fi

if [[ "$CONFIRM" == "1" ]]; then
  [[ -n "$RETURN_URL" ]] || { echo "--confirm needs --return-url" >&2; exit 1; }
  echo "Confirming server-side with ${PM}…" >&2
  RESP=$(curl -s "https://api.stripe.com/v1/payment_intents/${PI}/confirm" \
    -u "${STRIPE_SECRET_KEY}:" \
    -d "payment_method=${PM}" \
    --data-urlencode "return_url=${RETURN_URL}")

  URL=$(printf '%s' "$RESP" | python3 -c '
import json,sys
d = json.load(sys.stdin)
na = d.get("next_action") or {}
print(((na.get("redirect_to_url") or {}).get("url")) or "")')

  echo >&2
  echo "PaymentIntent : $PI" >&2
  echo "Status        : $(printf '%s' "$RESP" | python3 -c 'import json,sys;print(json.load(sys.stdin).get("status",""))')" >&2
  echo >&2
  if [[ -n "$URL" ]]; then
    echo "Challenge URL (navigate the webview here, TOP LEVEL, not in a frame):" >&2
    echo "$URL"
  else
    echo "No redirect_to_url. Frictionless, or already resolved." >&2
    printf '%s\n' "$RESP" | python3 -m json.tool >&2
  fi
  exit 0
fi

PK="${STRIPE_PUBLISHABLE_KEY:-}"

emit(){  # $1 = client secret
  local cs="$1" url=""
  if [[ -n "$PK" ]]; then
    url="${STORE}?pk=${PK}&cs=${cs}"
  fi
  if [[ -n "$url" ]]; then
    echo "$url"
  else
    echo "$cs"
  fi
}

if [[ "$COUNT" -gt 1 ]]; then
  echo >&2
  echo "Generating $COUNT intents…" >&2
  echo >&2
  emit "$CS"
  for _ in $(seq 2 "$COUNT"); do
    R=$(curl -s https://api.stripe.com/v1/payment_intents \
      -u "${STRIPE_SECRET_KEY}:" -d amount="${AMOUNT}" -d currency="${CURRENCY}" \
      -d "payment_method_types[]=card" \
      -d "payment_method_options[card][request_three_d_secure]=challenge")
    C=$(printf '%s' "$R" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("client_secret",""))')
    [[ -n "$C" ]] && emit "$C"
  done
  echo >&2
  echo "One line = one attempt. Work down the list." >&2
  [[ -z "$PK" ]] && echo "Set STRIPE_PUBLISHABLE_KEY to get full URLs instead of bare secrets." >&2
  exit 0
fi

echo >&2
echo "PaymentIntent : $PI" >&2
echo >&2

LINK="$(emit "$CS")"

# Copy to the clipboard. The iOS Simulator shares the Mac clipboard, so
# this is also how you get the value into the app without typing it.
if command -v pbcopy >/dev/null; then
  printf '%s' "$LINK" | pbcopy
  echo "Copied to clipboard." >&2
fi

if [[ -n "$PK" ]]; then
  echo "Ready-to-use link (key and secret prefilled):" >&2
else
  echo "Client secret (set STRIPE_PUBLISHABLE_KEY to get a prefilled link instead):" >&2
fi
echo "$LINK"

if [[ "$OPEN" == "1" ]]; then
  if [[ -z "$PK" ]]; then
    echo >&2; echo "--open needs STRIPE_PUBLISHABLE_KEY set." >&2; exit 1
  fi
  echo >&2; echo "Opening…" >&2
  open "$LINK"
fi

cat >&2 <<'EOF'

Test cards:
  4000 0000 0000 3220   always challenge, then succeed  (primary)
  4000 0084 0000 1629   challenge, then decline
  4242 4242 4242 4242   no challenge (control)
  Any future expiry, any CVC.

One intent = one attempt. Re-run for each test, or use --count 5.
EOF
