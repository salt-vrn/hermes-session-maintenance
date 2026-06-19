🌐 [Русский](README.ru.md)

# Session Maintenance for Hermes Agent

A zero-token monthly cleanup script for [Hermes Agent](https://hermes-agent.nousresearch.com) that closes zombie sessions, prunes old data, and reclaims disk space — all without spending a single LLM token.

## The Problem

Hermes stores every session and message in `state.db` (SQLite). Over months of use:

- **Zombie sessions** (never closed) leak memory
- **FTS5 indexes** grow with every message
- **SQLite never releases pages** without VACUUM
- **RAM usage climbs** as the gateway loads session data

This script solves all four issues automatically.

## What It Does

For each Hermes profile (default + all named):

| Step | Action | Threshold |
|------|--------|-----------|
| 1 | Close zombie sessions | `ended_at IS NULL` and older than 1 day |
| 2 | Prune ended sessions | Older than 7 days (messages + FTS cascade) |
| 3 | VACUUM state.db | Reclaim disk space |

## Quick Start

```bash
# Copy the script
mkdir -p ~/.hermes/scripts
cp scripts/session-maintenance.sh ~/.hermes/scripts/
chmod +x ~/.hermes/scripts/session-maintenance.sh

# Run manually
bash ~/.hermes/scripts/session-maintenance.sh
```

### Schedule as Hermes Cron

Ask your agent:

> "Create a monthly cron job to run session-maintenance.sh on the 1st at 04:00"

Or use `/cron create` with:
- **Schedule:** `0 4 1 * *`
- **Script:** `session-maintenance.sh`
- **no_agent:** `true`
- **deliver:** `origin`

## Output Example

```
=== Session Maintenance Start ===
  default: zombies=3 pruned=12 freed=45MB remaining=150 sessions, 8420 messages
  frame: zombies=0 pruned=2 freed=8MB remaining=45 sessions, 2100 messages
=== Session Maintenance Done ===
```

## Configuration

Edit the top of `session-maintenance.sh`:

```bash
DAYS_ZOMBIE=1    # Close sessions older than N days with no ended_at
DAYS_PRUNE=7     # Delete ended sessions older than N days
```

## How It Works

1. **Profile discovery** — automatically finds `state.db` in `~/.hermes/` and `~/.hermes/profiles/*/`
2. **Zombie closure** — sets `ended_at = started_at + 3600` for abandoned sessions
3. **Pruning** — uses `hermes sessions prune` to remove old sessions with cascade
4. **VACUUM** — rebuilds SQLite file, returning unused pages to OS
5. **Report** — per-profile stats with freed space

## Safe by Design

- Active sessions (< 1 day old) are **never touched**
- Only ended sessions older than 7 days are pruned
- Each profile is processed independently
- Reports before/after stats

## Requirements

- Hermes Agent installed
- Bash 4+
- Python 3 (for SQLite operations — comes with Hermes)

## License

MIT

---

> A project by [NeiroHost.ru](https://neirohost.ru) — AI-agent hosting powered by Hermes and OpenClaw
