---
title: Kiefer Build Pipeline — Using Existing Infrastructure
date: 2025-05-11
tags: [kiefer, build-pipeline, n8n, telegram, infrastructure]
status: ready-for-build
priority: high
project: "[[Kiefer AI Coworker System]]"
---

# Kiefer Build Pipeline — Telegram → GitHub → Vercel

> [!important] Infrastructure Reality Check
> **Hermes is NOT installed.** It was a planning concept, not a deployed system. The actual
> Kiefer infrastructure is n8n on AWS with 43 live workflows, a working Telegram bot, and
> a Task Dispatcher already routing jobs. **Build on what exists. Do not add Hermes.**

---

## 1. What's Already Live (Verified via n8n API)

| System | Location | Status | Role |
|--------|----------|--------|------|
| n8n | AWS 52.62.49.122 | LIVE | Orchestration brain, 43 workflows |
| Kiefer: Task Dispatcher | n8n | Active | Webhook -> route -> Telegram |
| Kiefer: Mission Orchestrator | n8n | Active | Multi-step job coordination |
| Kiefer: Error Handler | n8n | Active | Catches failed workflow runs |
| CrewConnect Telegram Bot | n8n | Active | Live Telegram trigger + command routing |
| D4 VPS | DigitalOcean AMS 4GB | LIVE | Claude Code IDE host |
| Vercel | discman24 account | LIVE | Deploy target |
| GitHub | discman24/* | LIVE | Repo host |

**The Telegram <-> n8n <-> Telegram loop already works.** The build pipeline is an extension of existing infrastructure, not a new system.

---

## 2. Architecture Decision: D4 vs n8n-Direct vs Hybrid

Three ways n8n can execute a build. This is the core architectural choice.

### Option A: n8n -> Anthropic API directly (no D4)
n8n calls Claude API via HTTP Request node. Claude returns complete code as text. n8n writes files to GitHub via API. Vercel deploys.

```
Telegram -> n8n -> Anthropic API -> code text -> GitHub API -> Vercel -> URL -> Telegram
```
- No D4 dependency — works even if D4 is down
- Fastest path — no SSH, no build server
- Fully within existing n8n capability
- No `npm run build` verification — broken code can reach Vercel
- Single-file or simple multi-file only — no dependency resolution
- No iterative fix loop — one-shot generation only

### Option B: n8n -> D4 build agent (Claude Code `-p`)
n8n POSTs spec to a lightweight webhook listener on D4. D4 runs `claude -p` non-interactively. Claude Code scaffolds, builds, verifies. D4 pushes to GitHub. Vercel deploys.

```
Telegram -> n8n -> D4 webhook -> Claude Code -p -> npm build verify -> git push -> Vercel -> n8n -> Telegram
```
- Full Claude Code agent loop — iterative, self-correcting
- `npm run build` verification before push — no broken deploys
- Handles complex multi-component apps
- Requires D4 webhook listener setup
- D4 as single point of failure
- Build time 5-15 min — longer feedback loop

### Option C: Hybrid (Recommended)
Route by complexity. n8n decides which path based on spec.

```
Simple (single page, no framework build needed):
  n8n -> Anthropic API -> GitHub API -> Vercel -> URL  [~2 min]

Complex (multi-component, needs npm build):
  n8n -> D4 -> Claude Code -p -> git push -> Vercel -> URL  [~10-15 min]
```

**Decision: Build Option A first. It uses zero new infrastructure. Add Option B (D4 path) only after Option A is proven and you hit a build complexity wall.**

---

## 3. Full Pipeline Architecture (Option A — Build This First)

```
+-----------------------------------------------------------------+
|  You (Telegram)                                                  |
|  "/build" or "build me..."                                       |
+--------------------------+---------------------------------------+
                           |
                           v
+-----------------------------------------------------------------+
|  AWS n8n — Kiefer Build Workflow (NEW)                          |
|                                                                  |
|  [Telegram Trigger]                                              |
|       v                                                          |
|  [Detect /build intent]                                          |
|       v                                                          |
|  [Spec Clarification Loop] <--- Telegram back-and-forth          |
|  (ask 3 questions, collect answers, confirm)                     |
|       v "go" received                                            |
|  [Assemble prompt with full spec + stack context]                |
|       v                                                          |
|  [Anthropic API — generate complete app code]                    |
|  model: claude-sonnet-4-5  max_tokens: 8000                      |
|       v                                                          |
|  [Parse code blocks from response]                               |
|       v                                                          |
|  [GitHub API — create repo + push files]                         |
|  POST /user/repos -> PUT /contents per file                      |
|       v                                                          |
|  [Wait 90s for Vercel auto-deploy]                               |
|       v                                                          |
|  [Vercel API — get deploy URL]                                   |
|       v                                                          |
|  [Telegram — send URL]                                           |
|  "mf-quiz live: https://mf-quiz-xxx.vercel.app"                  |
+-----------------------------------------------------------------+
```

---

## 4. The Spec Clarification Loop (Anti-Vague-Prompt System)

This is the most important piece. n8n holds conversation state via a session store (n8n's built-in workflow data or a simple Supabase table — same pattern as CrewConnect already uses).

When `/build` or "build me" is detected, Kiefer asks **exactly 3 questions** before touching any code. No more, no less.

### The 3 Questions

```
Kiefer: "Got it — let me make sure I build exactly what you need.
Three quick questions:

1. Name: What should this app be called? (used as repo name, e.g. 'mf-quiz')

2. Core function: In one sentence, what does it DO?
   (e.g. '10-question quiz on Market Failure with score at end')

3. Look & feel: Any specific design direction?
   (e.g. 'clean minimalist', 'blue-cyan SIA colours', 'dark mode', or just 'your call')

Reply with three answers or all in one message."
```

After Eric replies, Kiefer confirms:

```
Kiefer: "Building:
Name: mf-quiz
Function: 10-question JC Economics quiz, Market Failure topic, score summary at end
Design: Clean card UI, blue accent, mobile responsive

Stack: Vite + React + Tailwind, Vercel deploy
Time: ~2 minutes

Reply 'go' to start, or correct anything."
```

Eric: "go"

Build starts. No more questions.

### State Management in n8n

n8n tracks the conversation using the session `chat_id` from Telegram as the key. A simple Code node maintains state:

```javascript
// State stored in Supabase build_sessions table (TTL via created_at)
const state = {
  chat_id: "...",
  stage: "q1" | "confirming" | "building" | "done" | "failed",
  name: "",
  function: "",
  design: "",
  started_at: timestamp
};
```

The Telegram Trigger node already captures `chat_id` — the CrewConnect bot proves this pattern works.

---

## 5. Anthropic API Prompt (The Build Brain)

The prompt sent to Claude from n8n after "go":

```
You are Kiefer, an expert frontend developer.
Build a complete, production-ready single-page app from this spec.

SPEC:
Name: {{name}}
Function: {{function}}
Design: {{design}}

STACK (mandatory):
- Vite 6 + React 18 + TypeScript
- Tailwind CSS via CDN (no PostCSS, no build config)
- Single index.html + one App.tsx component
- No external dependencies beyond React + ReactDOM (CDN)
- Must render correctly when opened directly in a browser

STANDARDS:
- Realistic data only — no "Lorem ipsum", no "TODO", no placeholders
- Mobile responsive (flex/grid, responsive breakpoints)
- Clean, modern UI — not a wireframe
- All functionality complete — no stub functions

OUTPUT FORMAT (strict):
Return ONLY a JSON object with this structure:
{
  "files": [
    {"path": "index.html", "content": "...full file content..."},
    {"path": "src/App.tsx", "content": "...full file content..."},
    {"path": "src/main.tsx", "content": "...full file content..."},
    {"path": "package.json", "content": "..."},
    {"path": "vite.config.ts", "content": "..."},
    {"path": "tsconfig.json", "content": "..."}
  ],
  "description": "one sentence describing what was built"
}

No preamble. No explanation. Only the JSON object.
```

n8n parses the JSON, extracts `files`, pushes each file to GitHub via the Contents API.

---

## 6. GitHub Push via n8n (No D4 Needed)

n8n pushes files using GitHub REST API. Each file is a separate HTTP Request node (or a Code node looping over the files array).

```javascript
// In n8n Code node — push all files to new repo
const token = $credentials.githubToken;
const owner = "discman24";
const repo = buildSpec.name;
const files = parsedResponse.files;

// 1. Create repo
await $http.request({
  method: 'POST',
  url: 'https://api.github.com/user/repos',
  headers: { 'Authorization': `token ${token}` },
  body: { name: repo, private: false, auto_init: false }
});

// 2. Push each file
for (const file of files) {
  const encoded = Buffer.from(file.content).toString('base64');
  await $http.request({
    method: 'PUT',
    url: `https://api.github.com/repos/${owner}/${repo}/contents/${file.path}`,
    headers: { 'Authorization': `token ${token}` },
    body: {
      message: `kiefer: initial build — ${repo}`,
      content: encoded
    }
  });
}
```

Vercel's GitHub integration detects the push to `main` automatically and deploys.

---

## 7. Premortem — Seven Failure Modes

> [!danger] You're mid-flight, send a build request, land 2 hours later, no URL. What failed?

### FM1: Spec clarification state lost — Kiefer forgets the conversation — HIGH
**Scenario:** You answer the 3 questions. Network blip. n8n workflow instance times out. Next message starts a fresh workflow with no memory of your answers. Kiefer asks the 3 questions again.
**Fix:** Store conversation state in Supabase (same pattern already used by CrewConnect). Key: `chat_id`. Record: `{stage, answers, started_at}`. TTL: 30 minutes. CrewConnect already has the Supabase connection — reuse it.

---

### FM2: Claude returns malformed JSON — file parsing breaks — HIGH
**Scenario:** Claude wraps the JSON in markdown fences (```json ... ```) or adds a preamble sentence. n8n's JSON parse fails. No files are pushed. Error Handler fires but Telegram message is generic.
**Fix:** n8n Code node strips ` ```json ` and ` ``` ` fences before parsing. Wrap in try/catch. On parse failure: send specific Telegram message "Build failed: couldn't parse code. Retrying once..." then retry with a stricter prompt append: "Return ONLY raw JSON. No markdown. No explanation."

---

### FM3: GitHub repo name collision — push fails silently — MEDIUM
**Scenario:** `discman24/mf-quiz` already exists from a previous build. GitHub API returns 422. n8n's HTTP Request node errors. Kiefer sends no Telegram message (if error handling isn't wired).
**Fix:** On 422 from repo creation, append timestamp to name: `mf-quiz-1715420000`. Inform Eric: "Repo name taken — using mf-quiz-1715420000 instead." Or: check repo existence first, offer to overwrite or rename.

---

### FM4: Vercel doesn't auto-deploy new repos — URL never generated — MEDIUM
**Scenario:** Eric's Vercel account has GitHub integration but new repos aren't automatically imported. Vercel only deploys repos that were explicitly linked. Push happens, GitHub shows the code, Vercel does nothing.
**Fix:** Pre-configure Vercel's GitHub App to auto-import all repos from `discman24`. Or: use Vercel Deploy Hooks — pre-create a generic deploy hook and call it after push. Better: validate during setup that auto-deploy works with a test repo before going live.

---

### FM5: App renders broken — white screen at the URL — MEDIUM
**Scenario:** Claude generates code with a subtle TypeScript error or a missing import. Vite builds it anyway (or Vercel builds it), the app loads, white screen. Eric shows the URL to a client.
**Fix (Option A path):** Prompt specifies CDN-only dependencies — no npm install required, Vite's build is simpler and less likely to fail. Include in prompt: "Test your logic mentally before outputting. The app must render on first load with zero console errors."
**Fix (Option B path):** D4 runs `npm run build` and catches errors before push. This is the main reason to eventually add Option B.

---

### FM6: n8n workflow times out on large code generation — MEDIUM
**Scenario:** Claude takes 45-90 seconds to generate a complex app. n8n's default HTTP Request timeout is 30 seconds. Request times out. Build silently fails.
**Fix:** Set n8n HTTP Request node timeout to 120 seconds for the Anthropic API call. Also: send "Building [name]..." Telegram message immediately after "go" so Eric knows the job started, even if result takes a while.

---

### FM7: Two concurrent build requests — second overwrites first — LOW
**Scenario:** Eric sends two build requests from Telegram within 5 minutes. Both workflows run simultaneously. The second GitHub push for repo B accidentally uses variables from repo A's context (n8n variable scoping bug).
**Fix:** n8n workflow uses `chat_id` as a mutex key. If a build is in progress for a `chat_id`, reject new requests: "Still building [name] — I'll let you know when it's done." Queue model is overkill for now.

---

## 8. Setup Checklist

### n8n credentials (one-time)
- [ ] GitHub token (repo scope) stored as n8n credential: `discman24-github`
- [ ] Anthropic API key stored as n8n credential: `anthropic-api`
- [ ] Supabase connection verified (already used by CrewConnect) — add `build_sessions` table

### Supabase `build_sessions` table
```sql
CREATE TABLE build_sessions (
  chat_id TEXT PRIMARY KEY,
  stage TEXT NOT NULL,
  name TEXT,
  function TEXT,
  design TEXT,
  repo_url TEXT,
  deploy_url TEXT,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW()
);
```

### Vercel setup
- [ ] GitHub App configured to auto-import all `discman24/*` repos
- [ ] Test: create a test repo manually, confirm Vercel auto-deploys it within 2 minutes
- [ ] Note the auto-deploy URL pattern: `https://[repo-name]-[hash]-discman24.vercel.app`

### n8n workflow: Kiefer Build Pipeline
- [ ] Trigger: Telegram message containing `/build` or matching `build me|create app|scaffold|prototype`
- [ ] Stage 1: Send 3-question message, store `stage=q1` in Supabase
- [ ] Stage 2: Parse answers, send confirmation, store `stage=confirming`
- [ ] Stage 3: On "go", send "Building...", set `stage=building`, call Anthropic API
- [ ] Stage 4: Parse JSON response, push files to GitHub
- [ ] Stage 5: Wait 90s, fetch Vercel URL, send to Telegram, set `stage=done`
- [ ] Error path: on any failure -> Telegram error message with job ID -> log to n8n execution

### Connect to Task Dispatcher
- [ ] Add "build" as a new route type in `Keifer: Task Dispatcher` -> Route by Type switch
- [ ] Or: handle build intent directly in a new workflow triggered by the existing Telegram bot

---

## 9. Option B — D4 Build Agent (Add Later)

When Option A hits its limit (complex apps, npm dependency failures, iterative builds), add this:

**D4 additions needed:**
```bash
# On D4 — install build agent dependencies
npm install -g @anthropic-ai/claude-code
pip3 install fastapi uvicorn --break-system-packages

# Create /opt/kiefer/agent.py — simple webhook listener
# POST /build {spec, name} -> runs claude -p -> git push -> returns job_id
# GET /build/{job_id} -> returns {status, url, log_tail}

# Systemd service: kiefer-build-agent
# Port: 7878 (internal, not exposed publicly)
# n8n calls via internal DigitalOcean network or Tailscale
```

n8n calls `http://D4_IP:7878/build` instead of Anthropic API directly. Everything else in the pipeline stays the same.

**Trigger to add Option B:** Two consecutive Option A builds that produce white-screen apps due to missing npm dependencies.

---

## 10. Cowork Dispatch

**Mission:** Build Kiefer Build Pipeline as new n8n workflow using existing infrastructure
**Owner:** Build on AWS n8n — no new infrastructure required
**Estimated active time:** 3-4 hours

| Phase | Task | Time | Blocker? |
|-------|------|------|----------|
| 0 — DB | Add `build_sessions` table to Supabase | 15 min | No |
| 1 — Credentials | GitHub token + Anthropic key as n8n credentials | 15 min | No |
| 2 — Vercel test | Confirm auto-deploy works on new repos | 20 min | No |
| 3 — Workflow build | Kiefer Build Pipeline n8n workflow (all 5 stages) | 90 min | No |
| 4 — Task Dispatcher | Add "build" route to existing Task Dispatcher | 20 min | No |
| 5 — E2E test | Full Telegram -> build -> URL cycle, 3 test runs | 30 min | All above |

**Validation gate:** Send `/build` from Telegram. Answer 3 questions. Reply "go". Receive a live Vercel URL in under 5 minutes with a working app that matches the spec. Run this 3 times with different specs before declaring operational.

---

> [!success] Verdict
> No new infrastructure needed. No Hermes. No D4 webhook listener. The existing n8n stack on AWS is the build engine. The Telegram bot is already live. GitHub and Vercel are already configured. The only new work is one n8n workflow (~90 min to build) + Supabase session table (~15 min). The spec clarification loop (3 questions -> confirm -> "go") eliminates vague prompts entirely. Total build time from Telegram message to live URL: 2-5 minutes.

---

## 11. Where to Send This for Build

**Push to:** `discman24/keifer` repo -> `tasks/` folder as `kiefer-build-pipeline.md`

**Then dispatch to Cowork as:** Work Plan — Kiefer Build Pipeline
- Assign to: Claude Code on D4
- Working directory: `/projects/kiefer/`
- Priority: High
- Dependencies: Supabase `build_sessions` table, n8n GitHub credential, Vercel auto-deploy confirmed

**Build sequence:** Phase 0 -> 1 -> 2 must complete before Phase 3. Don't start building the workflow until Vercel auto-deploy is confirmed working — that's the most common silent failure point.
