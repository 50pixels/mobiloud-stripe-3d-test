#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────
# Publish this folder to GitHub Pages under the 50pixels org.
#
#   ./publish.sh                 # private repo, tries to enable Pages
#   ./publish.sh --public        # public repo (needed on Free/Pro plans)
#   ./publish.sh --dry-run       # show what it would do, change nothing
#
# Works in place: this folder becomes a real git clone you can keep
# editing and pushing from. Re-running just commits and pushes changes.
#
# Prerequisite: the GitHub CLI, authenticated.
#   brew install gh && gh auth login
# ─────────────────────────────────────────────────────────────────────
set -euo pipefail

ORG="50pixels"
REPO="mobiloud-stripe-3d-test"
VISIBILITY="private"
BRANCH="main"
DRY=0
MSG="Update 3DS webview test harness"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --public)  VISIBILITY="public"; shift;;
    --private) VISIBILITY="private"; shift;;
    --org)     ORG="$2"; shift 2;;
    --repo)    REPO="$2"; shift 2;;
    --message|-m) MSG="$2"; shift 2;;
    --dry-run) DRY=1; shift;;
    -h|--help) sed -n '2,16p' "$0"; exit 0;;
    *) echo "unknown option: $1" >&2; exit 1;;
  esac
done

SLUG="$ORG/$REPO"
PAGES_URL="https://${ORG}.github.io/${REPO}/"

cd "$(dirname "$0")"

say(){ printf '\n\033[1m%s\033[0m\n' "$1"; }
run(){ if [[ "$DRY" == "1" ]]; then echo "  [dry-run] $*"; else "$@"; fi }

# ── preflight ────────────────────────────────────────────────────────
command -v gh  >/dev/null || { echo "GitHub CLI not installed.
  brew install gh && gh auth login" >&2; exit 1; }
command -v git >/dev/null || { echo "git not found" >&2; exit 1; }
gh auth status >/dev/null 2>&1 || { echo "Not signed in. Run: gh auth login" >&2; exit 1; }

# gh being authenticated does NOT mean git is. git push over HTTPS uses the
# credential helper, which can hold a stale token for a different account.
# GitHub answers 404 (not 403) for repos you cannot see, so that failure
# shows up as the very confusing "Repository not found" AFTER a clean commit.
# Point the helper at gh up front so the push cannot fail this way.
if ! git config --get-regexp '^credential\..*github\.com.*helper$' >/dev/null 2>&1; then
  echo "Wiring git's credential helper to gh (gh auth setup-git)…"
  run gh auth setup-git
fi

[[ -f index.html && -f return.html ]] || {
  echo "index.html / return.html missing. Are you in the right folder?" >&2; exit 1; }

# Refuse to publish if a Stripe secret key ever ended up in here.
if grep -rlE 'sk_(test|live)_[A-Za-z0-9]{10,}' . --exclude-dir=.git 2>/dev/null | grep -q .; then
  echo "STOP: a Stripe secret key appears in these files. Remove it first." >&2
  grep -rlE 'sk_(test|live)_[A-Za-z0-9]{10,}' . --exclude-dir=.git >&2
  exit 1
fi
echo "No Stripe secret keys in the files. Good."

# Cloudflare Worker is not used on Pages, and create-intent.sh replaces it.
[[ -f worker.js ]] && { echo "Removing worker.js (Cloudflare only)."; run rm -f worker.js; }

# ── Pages housekeeping, idempotent ───────────────────────────────────
[[ -f .nojekyll ]]  || run touch .nojekyll
[[ -f robots.txt ]] || run bash -c 'printf "User-agent: *\nDisallow: /\n" > robots.txt'
[[ -f .gitignore ]] || run bash -c 'printf ".DS_Store\n*.local\n.env\n" > .gitignore'

say "Publishing $SLUG as $VISIBILITY"
echo "Pages URL will be: $PAGES_URL"

# ── git init in place ────────────────────────────────────────────────
if [[ ! -d .git ]]; then
  say "Initialising git repo here"
  run git init -q -b "$BRANCH"
else
  echo "Already a git repo."
fi

# ── create the remote repo if needed ─────────────────────────────────
if gh repo view "$SLUG" >/dev/null 2>&1; then
  echo "Remote repo $SLUG already exists."

  # An existing repo keeps its current visibility, so --public/--private
  # would otherwise be silently ignored. Reconcile it explicitly.
  CURRENT=$(gh repo view "$SLUG" --json visibility -q .visibility 2>/dev/null | tr '[:upper:]' '[:lower:]')
  if [[ -n "$CURRENT" && "$CURRENT" != "$VISIBILITY" ]]; then
    say "Changing visibility: $CURRENT -> $VISIBILITY"
    if [[ "$VISIBILITY" == "public" ]]; then
      echo "NOTE: git history becomes public too. Make sure no earlier commit"
      echo "      contains customer names, tickets or credentials."
    fi
    run gh repo edit "$SLUG" --visibility "$VISIBILITY" \
        --accept-visibility-change-consequences
  fi
else
  say "Creating $SLUG on GitHub"
  run gh repo create "$SLUG" "--$VISIBILITY" \
    --description "Stripe 3D Secure test harness for reproducing webview checkout failures. Test mode only, no secrets." \
    --disable-wiki

  # Verify it really landed, rather than discovering it at push time.
  if [[ "$DRY" != "1" ]] && ! gh repo view "$SLUG" >/dev/null 2>&1; then
    cat >&2 <<EOF

Repo creation reported success but $SLUG is still not visible.
Usually the org restricts who can create repositories. Ask an owner, or
publish under your own account instead:

  git remote set-url origin https://github.com/\$(gh api user -q .login)/$REPO.git
  gh repo create $REPO --$VISIBILITY --disable-wiki
  git push -u origin $BRANCH

EOF
    exit 1
  fi
fi

if [[ "$DRY" != "1" ]]; then
  git remote get-url origin >/dev/null 2>&1 \
    && git remote set-url origin "https://github.com/$SLUG.git" \
    || git remote add origin "https://github.com/$SLUG.git"
fi

# ── commit and push ──────────────────────────────────────────────────
say "Committing and pushing"
if [[ "$DRY" == "1" ]]; then
  echo "  [dry-run] would push: $(ls -A | grep -v '^\.git$' | tr '\n' ' ')"
else
  git add -A
  if git diff --cached --quiet 2>/dev/null && git rev-parse HEAD >/dev/null 2>&1; then
    echo "Nothing changed since the last commit."
  else
    git commit -q -m "$MSG"
    echo "Committed: $MSG"
  fi
  git branch -M "$BRANCH"
  if git push -q -u origin "$BRANCH" 2>/tmp/ml3ds-push.err; then
    echo "Pushed to $BRANCH."
  else
    sed 's/^/  /' /tmp/ml3ds-push.err >&2
    if grep -qi 'rejected\|fetch first\|non-fast-forward' /tmp/ml3ds-push.err; then
      cat >&2 <<EOF

The remote has history your local copy does not.

Do NOT run 'git pull' if you rewrote history deliberately, for example to
strip customer names from an earlier commit. Pulling merges that commit
straight back in.

Check what you have locally first:

  git log --oneline

If that is the clean history you want, replace the remote outright:

  # preferred, removes the old objects entirely
  gh auth refresh -s delete_repo
  gh repo delete $SLUG --yes
  gh repo create $SLUG --$VISIBILITY --disable-wiki
  git push -u origin $BRANCH

  # quicker, but the old commit lingers as an unreachable object
  git push --force -u origin $BRANCH

EOF
    elif grep -qi 'not found\|denied\|authentication' /tmp/ml3ds-push.err; then
      cat >&2 <<EOF

The commit is safe locally, only the push failed.

"Repository not found" here almost always means git is using a different
credential from gh. GitHub returns 404 rather than 403 for repos you
cannot see, which makes a permissions problem look like a missing repo.

Fix, in order:

  gh auth setup-git && git push -u origin $BRANCH

  # still failing? clear the stale keychain entry
  printf "protocol=https\nhost=github.com\n\n" | git credential-osxkeychain erase
  gh auth setup-git && git push -u origin $BRANCH

  # or bypass credential helpers entirely
  git remote set-url origin git@github.com:$SLUG.git
  git push -u origin $BRANCH

EOF
    fi
    exit 1
  fi
fi

# ── enable Pages ─────────────────────────────────────────────────────
say "Enabling GitHub Pages"
if [[ "$DRY" == "1" ]]; then
  echo "  [dry-run] would enable Pages from $BRANCH /"
elif gh api "repos/$SLUG/pages" >/dev/null 2>&1; then
  echo "Pages already enabled."
elif gh api -X POST "repos/$SLUG/pages" \
      -f "source[branch]=$BRANCH" -f "source[path]=/" >/dev/null 2>&1; then
  echo "Pages enabled from $BRANCH root."
else
  cat <<EOF

Could not enable Pages automatically.

Usual reason: **Pages from a PRIVATE repo needs a Team or Enterprise
plan.** On Free or Pro, the repo has to be public.

There are no secrets in these files, so public is safe here:

  gh repo edit $SLUG --visibility public --accept-visibility-change-consequences
  gh api -X POST repos/$SLUG/pages -f "source[branch]=$BRANCH" -f "source[path]=/"

Or turn it on by hand at https://github.com/$SLUG/settings/pages

EOF
fi

cat <<EOF

────────────────────────────────────────────────────────────
Repo   : https://github.com/$SLUG
Store  : ${PAGES_URL}index.html
Return : ${PAGES_URL}return.html

Pages takes a minute or two to go live on first publish.

Next:
  export STRIPE_SECRET_KEY=sk_test_xxx
  ./create-intent.sh
  open ${PAGES_URL}index.html      # paste pk_test key + client secret
                                    # pay with 4000 0000 0000 3220
  ./make-test-config.sh --base <configID> --url ${PAGES_URL}index.html
────────────────────────────────────────────────────────────
EOF
