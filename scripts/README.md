# Kiefer pipeline scripts

## `diagnose-connections.sh`

Health-checks every external connection the Kiefer build pipeline depends on:
Anthropic API, GitHub, Vercel, Supabase, and the Telegram bot
(KeiferOpenClawTestBot).

**Run it where the credentials live** — the n8n host (AWS `52.62.49.122`) or
your laptop — not from a sandbox that can't reach those services.

```bash
export ANTHROPIC_API_KEY=sk-ant-api03-...   # the value stored in n8n 'anthropic-api'
export GITHUB_TOKEN=ghp_...                 # repo scope
export VERCEL_TOKEN=...
export SUPABASE_URL=https://xxxx.supabase.co
export SUPABASE_KEY=...
export TELEGRAM_BOT_TOKEN=123456:ABC...

./scripts/diagnose-connections.sh
```

- Each check prints `PASS` / `FAIL` / `SKIP`, the HTTP status, and a fix hint.
- Unset vars are reported as `SKIP`, not failures.
- Exit code is non-zero if any **configured** connection failed.
- Secrets are never printed.

### Diagnosing the `invalid x-api-key` outage

That error is the **Anthropic** row. If it shows:

- `FAIL HTTP 401` → the key is revoked/rotated/malformed. Generate a fresh key
  at console.anthropic.com and paste it (no trailing whitespace) into the n8n
  `anthropic-api` credential, then re-run the n8n node.
- `PASS HTTP 200` → the key is fine; n8n is holding a different/stale value or a
  stray newline. Re-paste the verified key into the credential.

Crucially: **test the exact key that n8n stores.** A key that passes here but
fails in n8n means the mismatch is inside n8n, not the key itself.
