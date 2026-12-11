#!/usr/bin/env bash
# Run oac-apps's CI checks locally, before pushing a branch or opening a PR.
#
# Usage (from an oac-apps checkout, branch checked out):
#   ~/oat/oac-eldritch-things/tools/oac-apps-precheck.sh [--base REF] [--quick]
#
# Mirrors .github/workflows in CCI-MOC/oac-apps:
#   commitlint   every commit since the merge base, with the repo's own
#                .commitlintrc.js (header <= 60 characters, a blank line after
#                it, a body, body lines <= 75 unless unbreakable)
#   pre-commit   the repo's hooks on the files the branch changes
#   helm         scripts/helm-update-deps.sh, helm-lint-all.sh,
#                helm-unittest-all.sh, lua-test-all.sh (if lua is installed)
#   policy       scripts/check_hub_policy_compliance.py and
#                scripts/check_alert_routing.py (if uv is installed)
#
# --quick skips the helm and policy steps (commit message and pre-commit only,
# a few seconds), for use after amending a message.
#
# Exit: 0 if everything that ran passed, 1 if anything failed. A step that
# cannot run here (a missing tool) is a SKIP, said plainly, never a pass.
set -uo pipefail

BASE_REF=upstream/main
QUICK=0
while [ $# -gt 0 ]; do
  case "$1" in
    --base) BASE_REF="$2"; shift 2 ;;
    --quick) QUICK=1; shift ;;
    -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

git rev-parse --show-toplevel >/dev/null 2>&1 || { echo "not in a git checkout" >&2; exit 2; }
cd "$(git rev-parse --show-toplevel)" || exit 2
[ -f .commitlintrc.js ] || { echo "no .commitlintrc.js here: run from an oac-apps checkout" >&2; exit 2; }

git fetch -q "${BASE_REF%%/*}" 2>/dev/null
MB=$(git merge-base "$BASE_REF" HEAD) || { echo "no merge base with $BASE_REF" >&2; exit 2; }
NCOMMITS=$(git rev-list --count "$MB"..HEAD)
[ "$NCOMMITS" -gt 0 ] || { echo "nothing to check: HEAD has no commits beyond $BASE_REF" >&2; exit 2; }

if [ -t 1 ]; then G=$'\e[32m'; R=$'\e[31m'; Y=$'\e[33m'; B=$'\e[1m'; N=$'\e[0m'; else G=""; R=""; Y=""; B=""; N=""; fi
FAILED=0
step() { printf '\n%s== %s ==%s\n' "$B" "$*" "$N"; }
pass() { printf '  %sPASS%s %s\n' "$G" "$N" "$*"; }
fail() { printf '  %sFAIL%s %s\n' "$R" "$N" "$*"; FAILED=1; }
skip() { printf '  %sSKIP%s %s\n' "$Y" "$N" "$*"; }

printf '%soac-apps precheck%s  %s  (%d commit(s) since %s)\n' "$B" "$N" "$(git branch --show-current)" "$NCOMMITS" "$BASE_REF"

# --- commitlint ---------------------------------------------------------------
step "commitlint"
if command -v npx >/dev/null; then
  if out=$(npx --yes @commitlint/cli --from "$MB" --to HEAD 2>&1); then
    pass "$NCOMMITS commit message(s)"
  else
    fail "commit messages"
    printf '%s\n' "$out" | grep -E "✖|⧗|header|body|input:" | sed 's/^/       /' | head -20
    # The failing commit's header length is the usual cause, so say it.
    git log --format='%h %s' "$MB"..HEAD | while read -r h s; do
      [ "${#s}" -gt 60 ] && printf '       %s header is %d characters (limit 60): %s\n' "$h" "${#s}" "$s"
    done
  fi
else
  skip "npx not found: cannot run commitlint"
fi

# --- pre-commit ---------------------------------------------------------------
step "pre-commit (changed files)"
if command -v pre-commit >/dev/null; then
  if out=$(pre-commit run --from-ref "$MB" --to-ref HEAD 2>&1); then
    pass "hooks"
  else
    fail "hooks"
    printf '%s\n' "$out" | grep -v -E "^(Passed|Skipped|\(no files)|\.\.\.\.\.*(Passed|Skipped)$" | sed 's/^/       /' | head -30
  fi
else
  skip "pre-commit not installed"
fi

if [ "$QUICK" = 1 ]; then
  step "helm and policy"; skip "--quick"
else
  # --- helm ---------------------------------------------------------------------
  step "helm"
  if ! command -v helm >/dev/null; then
    skip "helm not installed"
  else
    helm plugin list 2>/dev/null | grep -q unittest || helm plugin install --verify=false https://github.com/helm-unittest/helm-unittest >/dev/null 2>&1
    for s in helm-update-deps helm-lint-all helm-unittest-all; do
      [ -x "scripts/$s.sh" ] || { skip "scripts/$s.sh not found"; continue; }
      if out=$("./scripts/$s.sh" 2>&1); then pass "$s"; continue; fi
      if [ "$s" = helm-unittest-all ]; then
        # helm 4 and this plugin version fail the same 8 charts on a clean
        # upstream/main here (2026-12-11), while CI's pinned versions pass. So
        # fail only on a chart this branch touches; say the rest plainly.
        touched=$(git diff --name-only "$MB"..HEAD | sed -n 's#^charts/\([^/]*\)/.*#\1#p;s#^\(core-applicationsets\|applicationsets\)/.*#\1#p' | sort -u)
        failing=$(printf '%s\n' "$out" | sed -n 's#^ FAIL  .*\tcharts/\([^/]*\)/tests/.*#\1#p;s#^ FAIL  .*\t\([a-z-]*applicationsets\)/tests/.*#\1#p' | sort -u)
        mine=$(comm -12 <(printf '%s\n' "$touched") <(printf '%s\n' "$failing"))
        if [ -n "$mine" ]; then fail "$s: failing in chart(s) this branch changes: $(echo $mine)"; printf '%s\n' "$out" | grep -A12 -E "FAIL .*($(echo $mine | tr ' ' '|'))/" | head -30 | sed 's/^/       /'
        else skip "$s: $(printf '%s\n' "$out" | grep -c '^ FAIL ') suite(s) fail here, none in a chart this branch changes (they fail the same on upstream/main locally; CI is the authority)"; fi
      else
        fail "$s"; printf '%s\n' "$out" | tail -15 | sed 's/^/       /'
      fi
    done
    if [ -x scripts/lua-test-all.sh ]; then
      if command -v lua5.4 >/dev/null || command -v lua >/dev/null; then
        if out=$(./scripts/lua-test-all.sh 2>&1); then pass "lua-test-all"; else fail "lua-test-all"; printf '%s\n' "$out" | tail -15 | sed 's/^/       /'; fi
      else
        skip "lua-test-all: lua is not installed (CI runs it)"
      fi
    fi
  fi

  # --- policy scripts -----------------------------------------------------------
  step "policy"
  if command -v uv >/dev/null; then
    for s in check_hub_policy_compliance check_alert_routing; do
      [ -f "scripts/$s.py" ] || { skip "scripts/$s.py not found"; continue; }
      if out=$(uv run "scripts/$s.py" 2>&1); then pass "$s"; else fail "$s"; printf '%s\n' "$out" | tail -15 | sed 's/^/       /'; fi
    done
  else
    skip "uv not installed: check_hub_policy_compliance.py and check_alert_routing.py not run (CI runs them)"
  fi
fi

printf '\n'
if [ "$FAILED" = 0 ]; then printf '%sall that ran passed%s (SKIPs above did not run)\n' "$G" "$N"; exit 0
else printf '%sfailed: do not push%s\n' "$R" "$N"; exit 1; fi
