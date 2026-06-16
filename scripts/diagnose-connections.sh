#!/usr/bin/env bash
#
# Kiefer pipeline connection diagnostics
# -------------------------------------
# Health-checks every external service the Kiefer build pipeline depends on
# (see tasks/kiefer-build-pipeline.md). Run this where the credentials live —
# the n8n host (AWS 52.62.49.122) or your laptop — with the relevant env vars
# exported. Each check prints PASS / FAIL / SKIP, the HTTP status code, and a
# remediation hint. Secrets are never printed.
#
# Usage:
#   export ANTHROPIC_API_KEY=sk-ant-api03-...
#   export GITHUB_TOKEN=ghp_...            # repo scope
#   export VERCEL_TOKEN=...
#   export SUPABASE_URL=https://xxxx.supabase.co
#   export SUPABASE_KEY=...                # service_role or anon key
#   export TELEGRAM_BOT_TOKEN=123456:ABC...
#   ./scripts/diagnose-connections.sh
#
# Any var you leave unset is reported as SKIP rather than failing the run.
# Exit code is non-zero if any configured connection FAILED.

set -uo pipefail

ANTHROPIC_MODEL="${ANTHROPIC_MODEL:-claude-sonnet-4-5}"

pass=0; fail=0; skip=0

green() { printf '\033[32m%s\033[0m' "$1"; }
red()   { printf '\033[31m%s\033[0m' "$1"; }
yellow(){ printf '\033[33m%s\033[0m' "$1"; }

report() { # name  result(PASS|FAIL|SKIP)  detail
  local name="$1" result="$2" detail="$3"
  case "$result" in
    PASS) printf '  [%s] %-10s %s\n' "$(green PASS)" "$name" "$detail"; pass=$((pass+1));;
    FAIL) printf '  [%s] %-10s %s\n' "$(red FAIL)"   "$name" "$detail"; fail=$((fail+1));;
    SKIP) printf '  [%s] %-10s %s\n' "$(yellow SKIP)" "$name" "$detail"; skip=$((skip+1));;
  esac
}

echo "Kiefer connection diagnostics — $(date -u '+%Y-%m-%d %H:%M:%SZ')"
echo "------------------------------------------------------------"

# 1. Anthropic API — the one that's been throwing invalid x-api-key
if [ -n "${ANTHROPIC_API_KEY:-}" ]; then
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 30 \
    https://api.anthropic.com/v1/messages \
    -H "x-api-key: ${ANTHROPIC_API_KEY}" \
    -H "anthropic-version: 2023-06-01" \
    -H "content-type: application/json" \
    -d "{\"model\":\"${ANTHROPIC_MODEL}\",\"max_tokens\":16,\"messages\":[{\"role\":\"user\",\"content\":\"ping\"}]}")
  case "$code" in
    200) report Anthropic PASS "HTTP 200 — key valid (model ${ANTHROPIC_MODEL})";;
    401) report Anthropic FAIL "HTTP 401 invalid x-api-key — key is revoked/rotated/malformed. Generate a new key in console.anthropic.com and update the n8n 'anthropic-api' credential.";;
    400) report Anthropic FAIL "HTTP 400 — key authenticated but request rejected (often credit balance or bad model id). Check billing + ANTHROPIC_MODEL.";;
    404) report Anthropic FAIL "HTTP 404 — model '${ANTHROPIC_MODEL}' not found for this key. Set ANTHROPIC_MODEL to a valid id.";;
    000) report Anthropic FAIL "no response — network/egress blocked from this host to api.anthropic.com.";;
    *)   report Anthropic FAIL "HTTP ${code} — unexpected. Re-run with -v for detail.";;
  esac
else
  report Anthropic SKIP "ANTHROPIC_API_KEY not set"
fi

# 2. GitHub — repo create + file push
if [ -n "${GITHUB_TOKEN:-}" ]; then
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 \
    https://api.github.com/user \
    -H "Authorization: Bearer ${GITHUB_TOKEN}" \
    -H "Accept: application/vnd.github+json")
  case "$code" in
    200) report GitHub PASS "HTTP 200 — token valid";;
    401) report GitHub FAIL "HTTP 401 — token bad/expired. Regenerate (repo scope) and update n8n 'discman24-github' credential.";;
    403) report GitHub FAIL "HTTP 403 — token valid but forbidden/rate-limited. Check scopes (needs repo) and rate limit.";;
    000) report GitHub FAIL "no response — egress to api.github.com blocked.";;
    *)   report GitHub FAIL "HTTP ${code} — unexpected.";;
  esac
else
  report GitHub SKIP "GITHUB_TOKEN not set"
fi

# 3. Vercel — deploy target
if [ -n "${VERCEL_TOKEN:-}" ]; then
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 \
    https://api.vercel.com/v2/user \
    -H "Authorization: Bearer ${VERCEL_TOKEN}")
  case "$code" in
    200) report Vercel PASS "HTTP 200 — token valid";;
    401|403) report Vercel FAIL "HTTP ${code} — token bad/expired. Create a new token at vercel.com/account/tokens and update n8n.";;
    000) report Vercel FAIL "no response — egress to api.vercel.com blocked.";;
    *)   report Vercel FAIL "HTTP ${code} — unexpected.";;
  esac
else
  report Vercel SKIP "VERCEL_TOKEN not set"
fi

# 4. Supabase — build_sessions state store
if [ -n "${SUPABASE_URL:-}" ] && [ -n "${SUPABASE_KEY:-}" ]; then
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 \
    "${SUPABASE_URL%/}/rest/v1/build_sessions?select=chat_id&limit=1" \
    -H "apikey: ${SUPABASE_KEY}" \
    -H "Authorization: Bearer ${SUPABASE_KEY}")
  case "$code" in
    200) report Supabase PASS "HTTP 200 — reachable, build_sessions readable";;
    401|403) report Supabase FAIL "HTTP ${code} — key rejected. Check SUPABASE_KEY (service_role/anon) and RLS policy on build_sessions.";;
    404) report Supabase FAIL "HTTP 404 — build_sessions table missing. Create it (see tasks/kiefer-build-pipeline.md §8).";;
    000) report Supabase FAIL "no response — bad SUPABASE_URL or egress blocked.";;
    *)   report Supabase FAIL "HTTP ${code} — unexpected.";;
  esac
else
  report Supabase SKIP "SUPABASE_URL and/or SUPABASE_KEY not set"
fi

# 5. Telegram — KeiferOpenClawTestBot trigger
if [ -n "${TELEGRAM_BOT_TOKEN:-}" ]; then
  body=$(curl -s --max-time 20 "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/getMe")
  if printf '%s' "$body" | grep -q '"ok":true'; then
    uname=$(printf '%s' "$body" | grep -o '"username":"[^"]*"' | head -1 | cut -d'"' -f4)
    report Telegram PASS "getMe ok — bot @${uname:-unknown} reachable"
  elif [ -z "$body" ]; then
    report Telegram FAIL "no response — egress to api.telegram.org blocked."
  else
    report Telegram FAIL "getMe failed — bot token invalid/revoked. Check @BotFather and update n8n Telegram credential."
  fi
else
  report Telegram SKIP "TELEGRAM_BOT_TOKEN not set"
fi

echo "------------------------------------------------------------"
printf 'Summary: %s passed, %s failed, %s skipped\n' \
  "$(green "$pass")" "$( [ "$fail" -gt 0 ] && red "$fail" || echo "$fail")" "$(yellow "$skip")"

if [ "$fail" -gt 0 ]; then
  echo "One or more configured connections FAILED — see hints above."
  exit 1
fi
echo "All configured connections healthy."
exit 0
