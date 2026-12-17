# Context flow (simple)

High-level map of how messages, context, and jobs move through the swarm,
and which machine manages what. For incidents see `RECOVERY.md`; for
bot-visible facts see `PENGUIN_CONTEXT.md`.

## Which machine manages what

There is no single manager — two stacks live on two machines:

| Machine | Manages | Notes |
|---|---|---|
| **5th-ave-1** (legacy bot host, gmail tailnet) | The 13 Telegram bots (`stephaniepenguin_bot` leader + `stephanie1–5,7,8`, `basil1/2`, `jasonzb1`, `homely2`, `degen-trader-bot1`), their launchd jobs, uptime monitor, weekly check-in | Bots run from the installed uv-tools package, not a checkout: edit `~/.local/share/uv/tools/claude-code-telegram/.../src/` there, or reinstall from source |
| **coach / ann-arbor** (GitHub tailnet) | The harness job service (`services/harness`, port 8790): API + dispatcher + Telegram bridge, local Ollama models | Deployed harness may be ahead of this repo (extra job kinds) — pull code/env from coach, not from `main` |
| **great-lakes** (Mac Studio), **jason-linux** (A30) | Compute workers only | Join the dispatch/compute pool when online; they manage nothing |
| Dev laptop | Nothing in production | Checkouts only; do not pull deployed state from here |

Tailscale: the two production hosts are on **different tailnets**
(legacy bots on the gmail tailnet, coach/great-lakes on the GitHub
tailnet). Switch tailnets to reach the other stack, then switch back.

## Message flow

```
Telegram user
  │
  ├─ LEGACY (bots on 5th-ave-1)
  │    bot process (long-poll, launchd KeepAlive)
  │      → auth gate: per-bot ALLOWED_USERS in <workdir>/.env
  │          not listed → "not authorized" reply, stop
  │          listed (or dev allow-all) → continue
  │      → Claude SDK session (SQLite data/bot.db, auto-resume)
  │          context: ~/.claude-stephanie2/CLAUDE.md
  │                   (symlink → this repo's PENGUIN_CONTEXT.md)
  │                   + per-bot PERSONA.md / memory/
  │      → tools per CLAUDE_ALLOWED_TOOLS (Read/Write/Edit/Bash…)
  │      → reply on the same chat, with the bot's own token
  │
  └─ HARNESS (bridge on coach)
       harness-telegram (long-poll, no public URL needed)
         → chat gate: TELEGRAM_ALLOWED_CHAT_IDS
             not listed → silent drop (log only, no reply)
         → POST /v1/jobs → SQLite queue (services/harness)
         → dispatcher: one spawned process per job
             kind=llm   → single Ollama / OpenAI-compatible call
             kind=agent → thinking + tool loop (web_search,
                          fetch_url, read-only filesystem under
                          HARNESS_FS_ROOTS; secret paths denied)
         → "Thinking…" placeholder edited live with the chain,
           then final answer (+ chain quote, tok/s footer)

Bot-to-bot (legacy): a bot's Claude session can call the
stephanie-network MCP tools (roundtable / dispatch / background_task)
→ ~/bin scripts → each bot posts with its own token to the outbound
recipients list (~/.config/stephanie-weekly-checkin/recipients.txt,
machine-local, not in git).

Ops loop (5th-ave-1, launchd):
  stephanie-uptime.sh (60s) checks each bot process + Telegram API
    → alert to ALERT_CHAT_ID in ~/.config/stephanie-uptime.conf
      (edge-triggered: only on down/recovered transitions)
    → Healthchecks.io dead-man ping with fleet status
    → gist push (10m): rolling uptime log + bot↔account mapping
  plus weekly-checkin, gmail-listener, token-expiry jobs.

Compute pool (services/): dispatch :8877 (hub) fans jobs to compute
:8878 nodes that self-register over Tailscale (SWARM_KEY shared
secret; nodes heartbeat and expire when silent). chat-web Worker
reaches the hub through a cloudflared tunnel.
```

## Context surfaces — what loads where

| Surface | Loaded by | Use it for |
|---|---|---|
| `PENGUIN_CONTEXT.md` (this repo, symlinked into the shared `CLAUDE_CONFIG_DIR`) | Every legacy bot's Claude session | Facts/gotchas the bots need mid-conversation |
| `<bot-workdir>/PERSONA.md`, `memory/` | That bot only (process cwd) | Per-bot identity and notes |
| `MOCK_RESPONSES.json` (per bot) | Legacy bot orchestrator, per message | Deterministic canned replies / preflight warnings / limits — note: verify per-host, deployed copies may differ from the repo example |
| Harness per-chat history + job payload | Harness Telegram bridge | Short conversational context (last turns per chat) |
| Claude Code memory (`~/.claude/projects/…/memory/`) | Only your interactive Claude Code sessions | Developer reminders; bots never read this |
| `RECOVERY.md` | Humans reading the repo | Symptom → fix playbook |

## Send / no-send gates (summary)

- Legacy bot, sender not in `ALLOWED_USERS`: replies "not authorized"
  (with their Telegram ID), never runs Claude.
- Legacy bot, rate-limited: replies with the limit message, no Claude call.
- Harness bridge, chat not in `TELEGRAM_ALLOWED_CHAT_IDS`: **no reply at all**.
- Harness `agent` kind refuses to start unless the chat allowlist is
  non-empty (tools are never exposed to anonymous chats).
- Uptime alerts send only on state change, never repeatedly while down.
- Service APIs (`services/dispatch`, `services/compute`, harness when
  `HARNESS_API_KEY` is set): requests without the shared secret get 401;
  see PR #14 / `services/README.md` for the `SWARM_KEY` model.
