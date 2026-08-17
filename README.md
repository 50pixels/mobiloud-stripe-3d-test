# MobiLoud 3DS test store

A test rig for reproducing and fixing the "3D Secure challenge loads but never completes in the app" problem, without needing anyone else's sandbox.

This repository is public so that GitHub Pages can serve it. It contains no
credentials and no customer information. Keep it that way: investigation
notes, customer names and ticket references belong in internal tools, not
here.

## What is here

| File | What it does |
|---|---|
| `index.html` | The test store. Card form, three challenge delivery modes, environment probes, timestamped event log. |
| `return.html` | The return leg. This is the file that matters most, because the real bug is that the bank finishes and the shop never finds out. |
| `create-intent.sh` | Creates a Stripe test PaymentIntent with curl. No backend needed. |
| `make-test-config.sh` | Clones a real Canvas config and points it at the test store, so the schema is always valid. |
| `worker.js` | Optional. A Cloudflare Worker so the page can create its own intents instead of you pasting a secret each time. |

## Setup, about 20 minutes

### 1. Host it on a domain you control

**This matters and it is the one thing people get wrong.** Third-party cookie blocking is scoped by registrable domain, not hostname. A page on `checkout.stripe.com` framing `hooks.stripe.com` is same-site, so cookie blocking never fires and the test is meaningless.

Put `index.html` and `return.html` on any HTTPS host you own. Netlify drop, Cloudflare Pages, a subdomain of mobiloud.com. Not localhost, it needs a real hostname and a real certificate.

```
https://3ds-test.mobiloud.com/index.html
https://3ds-test.mobiloud.com/return.html
```

### 2. Get a Stripe test key

Sign up at dashboard.stripe.com, flip to **Test mode**, grab both keys from Developers → API keys. No business details needed for test mode.

### 3. Create an intent

```bash
export STRIPE_SECRET_KEY=sk_test_xxx
./create-intent.sh
```

Prints a client secret. Paste it and your `pk_test_…` into the page. Both are remembered in that browser.

**One intent is one attempt.** Re-run the script for each test. If you get bored of that, deploy `worker.js` and load the page as `index.html?api=https://your-worker.workers.dev`, then the Fetch button appears.

### 4. Make the Canvas config

```bash
# find a simple customer to use as the base
python3 "$OPS/ops-sim/bin/find_customer.py" <some-website>

./make-test-config.sh --base <configID> --url https://3ds-test.mobiloud.com/index.html
bash "$OPS/ops-sim/bin/ops_run_app.sh" --config "$OPS_WORKSPACE/local-configs/3ds-test/config.json" --fresh
```

Then make the comparison config, which is the one that actually answers the question:

```bash
./make-test-config.sh --base <affectedConfigID> --url https://3ds-test.mobiloud.com/index.html \
                      --name affected-clone
```

Same test store, the affected app's wrapper settings. If it fails there and passes on the clean config, the fault is in that configuration rather than in our app.

## The three modes

| Mode | What it does | Why you care |
|---|---|---|
| **Manual iframe** | We build the challenge frame ourselves. Genuinely cross-site. | **The arm that fails if third-party cookies are blocked.** This is the default and the important one. |
| **Top-level redirect** | Full page navigation to the challenge. First-party cookie treatment. | Should pass even with cookies blocked. If iframe fails and redirect passes, you have both your diagnosis and your fix. |
| **Stripe default** | Let Stripe.js show its own overlay. | Baseline. Proves the plumbing works before you start changing things. |

## Test cards

| Card | Behaviour |
|---|---|
| `4000 0000 0000 3220` | Always challenge, then succeed. **Primary.** |
| `4000 0084 0000 1629` | Challenge completes, then declines. "Challenge worked, payment still failed." |
| `4242 4242 4242 4242` | No challenge. Control, proves the harness works. |

Any future expiry, any CVC, any postcode. Tap a card in the page to copy it.

## Instrumentation

**Before you start the payment, tick "Preserve Log" in the Network tab.** The flow ends in a top-level redirect and you lose the entire log without it. This will catch you out at least once.

**iOS.** Needs `webView.isInspectable = true` in the debug build, mandatory since iOS 16.4. Then Safari → Settings → Advanced → Show features for web developers → Develop → Simulator → the page.

**Android.** `WebView.setWebContentsDebuggingEnabled(true)`, then `chrome://inspect/#devices`.

**Cookie visibility differs, and it matters.** Chrome DevTools shows blocked cookies explicitly, highlighted with the reason, plus an Issues panel. Safari Web Inspector has no equivalent, you infer it by reading the actual `Cookie` request header on the result POST. **That is why Android is the primary platform for the cookie experiment.**

The page's own event log covers most of what you need without DevTools. Copy it into the ticket.

## The experiment

| Arm | Platform | 3P cookies | Mode | Config | Expected if cookies are the cause |
|---|---|---|---|---|---|
| 1 | Android WebView | **on** | iframe | clean | passes |
| 2 | Android WebView | **off** (default) | iframe | clean | **fails** |
| 3 | Android WebView | off | redirect | clean | passes |
| 4 | iOS WKWebView | blocked (forced) | iframe | clean | **fails** |
| 5 | iOS WKWebView | blocked (forced) | redirect | clean | passes |
| 6 | iOS Safari, tracking prevention **off** | allowed | iframe | n/a | passes |
| 7 | Desktop Chrome | allowed | iframe | n/a | passes |
| 8 | iOS WKWebView | blocked | iframe | **affected clone** | does that config add a failure? |
| 9 | Android WebView | on | iframe | **affected clone** | isolates config from platform |

Android is the primary platform because it is the only one with a real toggle:

```java
CookieManager.getInstance().setAcceptThirdPartyCookies(webView, true);   // arm 1
CookieManager.getInstance().setAcceptThirdPartyCookies(webView, false);  // arm 2
CookieManager.getInstance().removeAllCookies(null);                      // between runs
```

It is per WebView instance, so both arms fit in one debug build behind a switch. **This is the only piece needing dev time.**

iOS has no toggle, ITP cannot be turned off in WKWebView. Arm 6 is the substitute: mobile Safari on the same Simulator with **Settings → Safari → Prevent Cross-Site Tracking** switched off gives a real "allowed" arm on the same OS and the same WebKit.

### Reading the results

| Result | Conclusion | Fix |
|---|---|---|
| Arm 2 fails, arm 1 passes | **Cookies are causal.** Proven. | Turn on third-party cookies on Android. On iOS, move the challenge to a top-level redirect. |
| Arm 3 passes while arm 2 fails | Redirect sidesteps it | Push toward redirect-based 3DS rather than framed |
| Arm 2 passes | Cookies are not the problem | Go to routing: external-URL rules, app-bound domains, popup handling, the navigation delegate |
| Arm 8 fails where arm 4 passes | It is that app's **configuration** | Bisect the config. External-URL routing rules first. |
| Arms 8 and 4 fail identically | It is **the wrapper itself** | Escalate internally. |

## What this rig cannot do

Being blunt, because it decides whether you can close the ticket.

**Stripe test mode never contacts a real bank.** Stripe's own docs call it a "mock authentication page": a Stripe-hosted screen with Complete and Fail buttons. No bank domain, no bank cookies, no fingerprint step, no real challenge messages, no banking app handoff.

**The iOS Simulator has no banking apps in it.** The single most likely real-world failure, where the shopper leaves for their bank's app and the checkout page is reloaded underneath them on the way back, **cannot be reproduced in the Simulator at all.** That needs a physical device.

So: this rig proves what the wrapper does with the generic pattern, and it can prove or disprove the cookie hypothesis outright. It cannot tell you how a real bank behaves.

**The test that settles it:** a live-mode transaction, real card, 50 cents, on a physical device, inside the app, inspector attached, then refunded immediately. Use a card from a European bank that reliably challenges. That is the only test with a real bank in it, and it costs less than a coffee.

## Next, once the rig works

Set up an Adyen test account. Their test environment has cards that deliberately simulate a **misbehaving bank**, which Stripe has no equivalent to:

| Card | Scenario |
|---|---|
| `4917 6100 0000 0042` | Bank sends an empty result |
| `4917 6100 0000 0059` | **Result timeout** |
| `4917 6100 0000 0067` | Invalid content in the authentication response |

Challenge password for browser integrations is `password`, anything else fails.

These will not tell you what any particular bank does. They tell you **how the wrapper behaves when a bank misbehaves**. If the app hangs on a white screen instead of showing an error on a timeout, that is a real bug worth fixing regardless, and worth a permanent QA fixture.

## Safety

- `create-intent.sh` refuses `sk_live_` keys.
- `worker.js` refuses live keys.
- The page shows a red **LIVE — CAREFUL** pill if you paste a live publishable key.
- `make-test-config.sh` writes only to the local-configs folder, which is a dead end by design. Nothing there reaches a customer.
