---
title: Empire Requiem — X Post Monitoring & Token Self-Healing
date: 2026-06-04
tags: [kiefer, empire-requiem, x-twitter, monitoring, n8n, oauth]
status: needs-verification
priority: high
project: "[[Kiefer AI Coworker System]]"
---

# Empire Requiem — X Post Monitoring & Token Self-Healing

> [!warning] Verify Before Build
> This spec is written from the failure log alone. **Verify every "VERIFY" callout against
> Secondbrain / the live n8n instance before building.** Workflow names, credential names, and
> X API access tier are assumed, not confirmed. Do not build until the verify gates pass.

---

## 1. What Failed (the log, decoded)

Raw failure:
```json
{"error":"token_refresh_failrd", "detail", "$helpers is not defined", "row is", 3, "success":false}
```

Cleaned up:
```json
{ "error": "token_refresh_failed", "detail": "$helpers is not defined", "row": 3, "success": false }
```

**The label is a red herring.** The real failure is `$helpers is not defined` — a JavaScript
`ReferenceError` thrown inside an n8n **Code node** that was manually refreshing the X OAuth token
(almost certainly a call like `$helpers.httpRequest(...)`). When that line threw, the `catch` block
mislabeled it as `token_refresh_failed`. `"row": 3` means it died on item index 3.

---

## 2. Root Cause — Two Problems

### Problem A — `$helpers` out of scope
In n8n, `$helpers` is available in the **Code node** but **not** in expressions (`{{ }}`), and the
per-item ("Run Once for Each Item") context binds it differently than "Run Once for All Items."
Function-node code uses `this.helpers`; pasting that into a Code node — or using `$helpers` in an
expression field — throws exactly this `ReferenceError`.

### Problem B — hand-rolled token refresh (the deeper bug)
X OAuth 2.0 uses **rotating refresh tokens**: every refresh **invalidates the old refresh token**
and returns a new one. A manual refresh that doesn't persist the *new* refresh token back to storage
means the **next** post genuinely fails with `token_refresh_failed`. This is the #1 X-API automation
killer — and it's why the workflow has a manual refresh node at all.

> [!note] VERIFY (Secondbrain)
> - Exact n8n workflow name for the Empire Requiem X poster (assumed: a dedicated posting workflow).
> - Which node throws `$helpers` — confirm it's a Code/Function node doing manual token refresh.
> - n8n version (affects `$helpers` scope behaviour).

---

## 3. The Fix (kills both problems)

**Stop refreshing tokens in a Code node. Let n8n manage the credential.**

- [ ] Reconfigure the X credential in n8n as a **native OAuth 2.0 credential** (or use the X/Twitter
      node / HTTP Request node with the predefined OAuth2 credential type).
- [ ] n8n then auto-refreshes the access token before each call **and persists the rotated refresh
      token** back into the credential store — the exact step the manual code was missing.
- [ ] **Delete** the manual `$helpers` refresh Code node entirely. Both the `ReferenceError` and the
      rotation failure disappear with it.

> [!note] VERIFY (Secondbrain)
> Confirm the X app's OAuth2 scopes include `tweet.write`, `users.read`, `offline.access`
> (`offline.access` is what issues the refresh token — without it there's nothing to refresh).

---

## 4. The Monitoring System (5 layers)

Reuse existing infra where possible — especially `Kiefer: Error Handler`.

| # | Layer | What it does | How |
|---|-------|--------------|-----|
| 1 | **Failure alerts** | Next failure pings Telegram instantly instead of being found later | Add an **Error Trigger** node to the Empire Requiem workflow → route to existing `Kiefer: Error Handler` → Telegram msg: workflow name, real error, item row |
| 2 | **Post confirmation** | "n8n success" ≠ "tweet is live" — verify it | Capture returned tweet ID → optional `GET /2/tweets/{id}` → log the live URL |
| 3 | **Token health check** | Catch token death *before* a scheduled post dies | Scheduled workflow every 6–12h: cheap call `GET /2/users/me`. On 401 → Telegram "X reauth needed for Empire Requiem" *before* the next post fails |
| 4 | **Auto-retry** | Survive transient blips | Set the post node's **Retry On Fail** = 3 attempts with backoff (native n8n setting, no code) |
| 5 | **Post log** | Keifer keeps a durable record | Append each attempt (status, tweet URL, error) to Supabase *or* an Obsidian note `empire-requiem/post-log.md` — ties into the 24/7 vault migration |

> [!important] Layer 3 is the one that would have caught THIS failure before it happened.
> Layer 1 tells you *after* a post dies; Layer 3 tells you *before*. Build Layer 3 even if you skip others.

---

## 5. Token Health Check — Workflow Detail (Layer 3)

```
[Schedule Trigger: every 8h]
      v
[HTTP Request: GET https://api.twitter.com/2/users/me]
   credential: X OAuth2 (native)   |   timeout: 30s   |   Retry On Fail: 2
      v
[IF status == 200] --yes--> [Set: last_healthy = now] --> [end]
      |
      no (401 / refresh error)
      v
[Telegram: "⚠️ Empire Requiem — X token unhealthy. Reauth needed before next post."]
      v
[Log to post-log: {check: 'token_health', status: 'FAIL', ts}]
```

> [!note] VERIFY (Secondbrain) — CRITICAL
> **X API access tier.** On X's **Free** tier, write (posting) works but **read endpoints are heavily
> restricted / rate-limited** — `GET /2/users/me` and `GET /2/tweets/{id}` may be unavailable or
> throttled, which would break Layers 2 and 3 as written. Confirm the tier:
> - **Free** → use a near-zero-cost write-based health signal instead (e.g. track consecutive post
>   successes; treat 401 on the *next real post* as the trigger), or upgrade to Basic.
> - **Basic+** → Layers 2 & 3 work as written.

---

## 6. Premortem — Failure Modes

### FM1: Native OAuth2 still 401s after switch — HIGH
**Scenario:** Switched to native credential but the stored refresh token was already burned by the old
manual refresh (rotation). First call 401s.
**Fix:** Re-run the OAuth2 connect flow once in n8n to mint a *fresh* refresh token after deleting the
manual node. One-time reauth.

### FM2: Free-tier read limits break the health check — HIGH
**Scenario:** `GET /2/users/me` returns 403/429 on Free tier. The health check itself starts alerting
constantly, becoming noise.
**Fix:** See §5 VERIFY. On Free tier, switch Layer 3 to a write-success counter rather than a read call.

### FM3: Error Trigger not actually wired — MEDIUM
**Scenario:** `Kiefer: Error Handler` exists but the Empire Requiem workflow's Error Trigger was never
connected to it. Failures log to n8n but never reach Telegram.
**Fix:** Confirm the workflow's Settings → "Error Workflow" points at `Kiefer: Error Handler`, OR add an
explicit Error Trigger node. Test by forcing a failure.

### FM4: Alert storm on repeated failures — LOW
**Scenario:** A scheduled poster fails every run for hours; you get 20 Telegram messages.
**Fix:** Dedupe in Error Handler — only alert on *state change* (healthy→failed), not every occurrence.

---

## 7. Setup Checklist

### Fix (do first)
- [ ] **VERIFY** workflow name + the offending Code node (§2)
- [ ] **VERIFY** OAuth2 scopes include `offline.access` (§3)
- [ ] Reconfigure X credential as native OAuth2; re-run connect flow for a fresh refresh token
- [ ] Delete the manual `$helpers` refresh Code node
- [ ] Test post → confirm success without the manual refresh node

### Monitoring
- [ ] **VERIFY** X API tier — Free vs Basic+ (§5, critical — gates Layers 2 & 3)
- [ ] Layer 1: wire Error Trigger → `Kiefer: Error Handler` → Telegram (confirm FM3)
- [ ] Layer 4: set Retry On Fail = 3 on the post node
- [ ] Layer 3: build Token Health Check workflow (§5), schedule every 8h
- [ ] Layer 2: add tweet-ID capture + confirmation (if tier allows)
- [ ] Layer 5: choose log target (Supabase table vs `empire-requiem/post-log.md`) and wire it
- [ ] Dedupe alerts on state change (FM4)

### Validation gate
- [ ] Force a fake failure → Telegram alert arrives within 1 min with the *real* error (not a red herring)
- [ ] Manually revoke/expire the token → health check catches it within one cycle and alerts *before* the next scheduled post
- [ ] Run 3 real posts → all confirmed live + logged

---

## 8. Open Questions for Secondbrain (resolve on the ground)
1. Exact n8n workflow name + node throwing `$helpers`?
2. Is `Kiefer: Error Handler` already wired to this workflow, or just existing?
3. X API tier — Free or Basic+? (gates Layers 2 & 3)
4. Log target preference — Supabase `x_post_log` table, or Obsidian `empire-requiem/post-log.md`?
5. Are posts scheduled (cron) or event-triggered? (changes where the health check sits in the flow)

> [!success] One-line summary
> The "token refresh" error is really a `$helpers` code bug masking a rotating-refresh-token problem.
> Fix = delete the manual refresh, use n8n's native OAuth2 credential. Monitor = Error-Trigger alerts +
> an 8-hourly token health check that catches token death *before* a post fails. Verify API tier and
> workflow names against Secondbrain before building.
