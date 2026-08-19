# 3DS webview test plan, iOS Simulator

Fourteen tests. Each isolates one variable. Run them in order, because the
early ones tell you whether the later ones are meaningful.

Fill in the results table as you go. A test with no recorded conditions is
not a result.

---

## What the Simulator can and cannot settle

Worth knowing before you spend a day on it.

**It can:**

- Prove whether the wrapper completes a 3DS flow at all
- Prove whether an iframe-delivered challenge behaves differently from a
  top-level redirect
- Prove whether the `postMessage` return leg survives WKWebView
- Prove whether a specific customer's configuration is what breaks it
- Prove whether injected code breaks it
- **Reproduce the EMVCo backgrounding mechanism** (test T6), which is the
  most likely real-world cause, without needing a bank app
- **Deliberately reproduce the suspected root cause** (test T12), which is
  the strongest single test in this plan

**It cannot:**

- Give you a clean third-party cookie A/B. ITP cannot be disabled in
  WKWebView, so there is no "cookies allowed" arm. T1 and T2 use Safari as
  a substitute and get you most of the way.
- Hand off to a real banking app. There are none in the Simulator.
- Tell you anything about a real bank's authentication page.

The Android cookie toggle is still the decisive experiment and still needs a
debug build. Treat this plan as everything you can learn while that is being
built, not as a replacement for it.

---

## Setup

```bash
cd ~/Documents/GitHub/mobiloud-stripe-3d-test
export STRIPE_SECRET_KEY=sk_test_xxx
export STRIPE_PUBLISHABLE_KEY=pk_test_xxx

OPS="$(cd "$(dirname "$(find ~/.claude "${CLAUDE_PLUGIN_ROOT:-/nonexistent}" \
  -name opsenv.sh -path '*/ops-setup/bin/*' 2>/dev/null | head -1)")/../.." && pwd)"
eval "$(bash "$OPS/ops-setup/bin/opsenv.sh" export)"

STORE="https://50pixels.github.io/mobiloud-stripe-3d-test/index.html"
```

Two configurations. Resolve the IDs first:

```bash
python3 "$OPS/ops-sim/bin/find_customer.py" <a-simple-app-website>     # CLEAN_ID
python3 "$OPS/ops-sim/bin/find_customer.py" <the-affected-website>     # SUBJECT_ID
```

```bash
# A. clean baseline, injection stripped
./make-test-config.sh --base <CLEAN_ID> --url "$STORE" --name 3ds-clean

# B. the affected app's wrapper settings, injection stripped
./make-test-config.sh --base <SUBJECT_ID> --url "$STORE" --name 3ds-subject

# C. same, but with their injected code left in
./make-test-config.sh --base <SUBJECT_ID> --url "$STORE" \
                      --name 3ds-subject-inject --keep-injection
```

Run one:

```bash
bash "$OPS/ops-sim/bin/ops_run_app.sh" \
  --config "$OPS_WORKSPACE/local-configs/3ds-clean/config.json" --fresh
```

**Always `--fresh` between tests.** Leftover cookies from the previous run
manufacture failures that are not real, and this plan is entirely about
cookies and session state.

**Attach Safari Web Inspector before starting any payment.** Develop →
Simulator → the page. Tick **Preserve Log** in the Network tab. The flow ends
in a top-level redirect and you lose everything without it.

---

## Phase 0: baseline. Is the harness sound?

### T0. Desktop Chrome, all three modes

```bash
./create-intent.sh --open      # once per mode
```

Card `4000 0000 0000 3220`, complete the challenge.

**Expected:** all three green. **If any fail, stop.** The harness is wrong and
every result after this is noise.

---

## Phase 1: is it WebKit, or is it the wrapper?

This phase separates "iOS blocks this" from "our app blocks this". Same engine,
same OS, different container.

### T1. Simulator Safari, cross-site tracking prevention ON (default), iframe

Open Safari in the Simulator, paste the link from `./create-intent.sh`.

### T2. Simulator Safari, cross-site tracking prevention OFF, iframe

Settings → Safari → **Prevent Cross-Site Tracking** → off. Then repeat.

**This pair is your cookie signal on iOS.** It is the closest thing available
to the Android A/B.

| T1 | T2 | Meaning |
|---|---|---|
| fail | pass | **Third-party cookies are causal.** ITP is blocking the challenge. Since ITP cannot be turned off in WKWebView, the fix is to stop using an iframe. |
| fail | fail | Not cookies. Something else in WebKit, or the harness. |
| pass | pass | WebKit is fine with this. Anything that fails later is **our wrapper**, which is a much better place to be. |

### T3. App, clean config, iframe

```bash
bash "$OPS/ops-sim/bin/ops_run_app.sh" \
  --config "$OPS_WORKSPACE/local-configs/3ds-clean/config.json" --fresh
```

Check the Environment panel first. It must say **MobiLoud app: yes** and
**Platform: iOS WKWebView**. If it says Safari, you are not testing what you
think you are.

**T3 versus T1 is the headline comparison of this whole plan.** Same OS, same
WebKit, same page, same card. Safari on one side, our wrapper on the other.

| T1 | T3 | Meaning |
|---|---|---|
| pass | **fail** | **It is the wrapper.** This is the result that matters most. Go to Phase 2 and 4. |
| pass | pass | The generic flow works in our app. The bug is config-specific or bank-specific. Go to Phase 3. |
| fail | fail | Platform-level. Not something we introduced. |

### T4. App, clean config, top-level redirect

### T5. App, clean config, Stripe default overlay

| Result | Meaning |
|---|---|
| T3 fails, T4 passes | **Framing is the problem, redirect is the fix.** Clean, actionable, and consistent with what Adyen publishes. |
| T3 and T4 both fail | The problem is not the delivery method. Look at routing and navigation handling. |
| T5 differs from T3 | Stripe's own overlay does something ours does not. Diff the network logs. |

---

## Phase 2: the mechanism EMVCo describes

This is the highest-value phase, because it tests the documented real-world
cause and needs no bank.

### T6. App, iframe, background the app mid-challenge

1. Start the payment, wait for the challenge frame to appear
2. **Do not complete it.** Press Home (Cmd+Shift+H) to background the app
3. Wait 10 seconds
4. Return to the app
5. Now complete the challenge

**What to watch:** does the page reload? Does the challenge frame survive? Does
the event log restart from zero? Does the status bar still say the challenge is
open?

EMVCo documents that returning from a backgrounded browser "essentially
behaves as a refresh of the tab", which destroys the challenge context. If that
happens here, **you have reproduced the reported symptom with no bank
involved**, and it explains why it only bites shoppers whose bank hands off to
an app.

### T7. Same as T6 but in redirect mode

If T6 fails and T7 survives, redirect mode is resilient to backgrounding and
that is a strong argument for changing the delivery method.

### T8. App, iframe, complete the challenge, then background before the result lands

Tight timing, worth two or three attempts. This targets the window where the
result POST is in flight. If the app loses it here, the shopper is charged and
the shop never finds out, which is the worst version of this bug.

---

## Phase 3: is it this customer's configuration?

### T9. App, subject config (injection stripped), iframe

### T10. App, subject config (injection stripped), redirect

### T11. App, subject config WITH their injected code, iframe

| Comparison | Meaning |
|---|---|
| T9 fails, T3 passes | **It is their configuration.** Bisect it. Start with the external-URL rules. |
| T11 fails, T9 passes | **It is their injected code.** Add items back a few at a time until it breaks again. |
| T9 and T3 behave the same | Their config is not the differentiator. |

---

## Phase 4: positive control. Break it on purpose.

**This is the single most valuable test in the plan.** Everything above is
looking for a failure. This one manufactures the suspected cause and checks
whether it produces the exact reported symptom. If it does, you have confirmed
the mechanism and you know precisely what to grep for across every customer
config.

### T12. Force the payment domain out of the app

Edit the clean config:

```bash
open "$OPS_WORKSPACE/local-configs/3ds-clean/config.json"
```

Add `hooks\.stripe\.com` to `regex_social_login` (or whichever external-URL
rule list that config uses). Validate and run:

```bash
python3 -c "import json,sys; json.load(open(sys.argv[1]))" \
  "$OPS_WORKSPACE/local-configs/3ds-clean/config.json" && echo valid
bash "$OPS/ops-sim/bin/ops_run_app.sh" \
  --config "$OPS_WORKSPACE/local-configs/3ds-clean/config.json" --fresh
```

**Expected if this is the mechanism:** the challenge opens somewhere outside
the app, you complete it, and the store page never learns the result. The event
log stops after `Iframe src set` and hits the 90 second timeout with
`NO postMessage after 90s`.

That log line is the fingerprint. If it matches what the customer describes,
this is the bug, and the fix is a configuration change of the same kind that
has already been applied to other apps.

**Remember to remove the rule afterwards.**

### T13. Check for app-bound domains

Independent of everything above, and a one-line check:

```bash
grep -rn "WKAppBoundDomains\|limitsNavigationsToAppBoundDomains" \
  "$OPS_CANVAS_REPO" 2>/dev/null || echo "not set anywhere, ruled out"
```

If it is set, navigation outside a list of ten domains fails outright. A 3DS
flow easily touches four: merchant, payment provider, 3DS server, bank.

### T14. Confirm cookie state across the round trip

In the app, on the clean config, with the Inspector open:

1. On the store page, console: `document.cookie`
2. Run a payment through to the return page
3. Read the context box on `return.html`, which prints `document.cookie`
4. In the Network tab, open the result POST and read the `Cookie` request header

Cookies present on the store page and absent on return means the return leg
dropped the session. Safari's Inspector will not tell you a cookie was blocked
or why, so this manual comparison is the only way to see it on iOS.

---

## Results table

Copy this and fill it in. Device, iOS version and config source on every row.

| ID | Config | Mode | Container | Result | Log signature | Notes |
|---|---|---|---|---|---|---|
| T0 | n/a | all 3 | desktop Chrome | | | |
| T1 | n/a | iframe | Sim Safari, ITP on | | | |
| T2 | n/a | iframe | Sim Safari, ITP off | | | |
| T3 | clean | iframe | app | | | |
| T4 | clean | redirect | app | | | |
| T5 | clean | stripe | app | | | |
| T6 | clean | iframe | app + background | | | |
| T7 | clean | redirect | app + background | | | |
| T8 | clean | iframe | app + background late | | | |
| T9 | subject | iframe | app | | | |
| T10 | subject | redirect | app | | | |
| T11 | subject+inject | iframe | app | | | |
| T12 | clean + forced rule | iframe | app | | | |
| T13 | n/a | n/a | code grep | | | |
| T14 | clean | iframe | app | | | |

Record for every run: iPhone model, iOS version, config source (local copy,
`--live`, or `--tool`), branch if not default, and whether it was `--fresh`.

---

## Decision tree

```
T0 fails ─────────────────────► harness is broken, fix that first

T1 pass, T3 fail ─────────────► THE WRAPPER
                                 └─ T4 pass?  → framing is the cause, redirect is the fix
                                 └─ T6 fail?  → backgrounding destroys the challenge
                                 └─ T12 match? → external-URL routing confirmed

T1 fail, T2 pass ─────────────► ITP / third-party cookies
                                 └─ no WKWebView fix, must stop framing

T3 pass, T9 fail ─────────────► THAT CUSTOMER'S CONFIG
                                 └─ T11 fail only? → injected code
                                 └─ else → bisect the external-URL rules

everything passes ────────────► not reproducible in test mode
                                 └─ go to the live-card test on a device
                                 └─ and the Adyen misbehaving-bank cards
```

---

## If everything passes

That is a real result, not a failure, but only if you record what you covered.
It means the generic flow works in our wrapper and the cause is something test
mode cannot reach: the real bank's authentication page, or the banking app
handoff.

At that point the two remaining tests are:

1. **Live card, physical device.** 50 cents on a European-issued card, inside
   the app, Inspector attached, refunded immediately. The only test with a real
   bank in it.
2. **Adyen test mode with the misbehaving-bank cards** (`4917 6100 0000 0059`
   for a result timeout). Tells you how the wrapper behaves when a bank times
   out, which is worth fixing regardless of this ticket.
