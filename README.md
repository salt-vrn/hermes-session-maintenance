🌐 [Русский](README.ru.md)

# hermes-session-maintenance

A zero-token monthly cleanup script for [Hermes Agent](https://hermes-agent.nousresearch.com) that closes zombie sessions, prunes old data, backs up state.db, and reclaims disk space — all without spending a single LLM token.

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
| 1 | Sanity check | Verify `started_at` is unix seconds (not ms/ISO) |
| 2 | Close zombie sessions | `ended_at IS NULL` and older than 1 day |
| 3 | Prune ended sessions | Older than 7 days (messages + FTS cascade) |
| 4 | Backup state.db | Timestamped copy in `~/.hermes/backups/` (30-day retention) |
| 5 | VACUUM state.db | Reclaim disk space |

## Quick Start

```bash
# Copy the script
mkdir -p ~/.hermes/scripts
cp scripts/session-maintenance.sh ~/.hermes/scripts/
chmod +x ~/.hermes/scripts/session-maintenance.sh

# Preview what would happen (safe, no changes)
bash ~/.hermes/scripts/session-maintenance.sh --dry-run

# Run for real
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
10:00:01 default: zombies=3 pruned=12 freed=45MB remaining=150 sessions, 8420 messages
10:00:05 frame: zombies=0 pruned=2 freed=8MB remaining=45 sessions, 2100 messages
=== Session Maintenance Done ===
```

Dry-run output:

```
=== Session Maintenance Start === (DRY-RUN)
10:00:01 default: [DRY-RUN] would close 3 zombie sessions
10:00:01 default: [DRY-RUN] would prune ended sessions older than 7 days
10:00:02 default: [DRY-RUN] would backup and VACUUM (45MB)
10:00:02 default: [DRY-RUN] current state: 150 sessions, 8420 messages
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
2. **Time format check** — verifies `started_at` is unix seconds; skips profile if format is unexpected
3. **Zombie closure** — sets `ended_at = started_at` for abandoned sessions (no fabricated duration)
4. **Pruning** — uses `hermes sessions prune` to remove old sessions with cascade (app-aware, safe)
5. **Backup** — copies state.db to `~/.hermes/backups/` before VACUUM (30-day retention)
6. **VACUUM** — rebuilds SQLite file, returning unused pages to OS
7. **Report** — per-profile stats with freed space

## ⚠️ Important: VACUUM and the Gateway

VACUUM requires an **exclusive lock** on the database. If the Hermes gateway is actively writing to state.db, VACUUM will fail with `database is locked`.

**Safe approaches:**
- Schedule during low-activity hours (e.g., 04:00) — most sessions are idle, VACUUM takes seconds on small databases
- Use `--dry-run` first to verify the script works correctly
- If VACUUM fails with `database is locked` — the backup is safe, retry next month

The script creates a backup before VACUUM as a safety net.

## Safe by Design

- Active sessions (< 1 day old) are **never touched**
- Only ended sessions older than 7 days are pruned
- `started_at` format is verified before any modifications
- `ended_at = started_at` (no fabricated durations)
- Backup before VACUUM with 30-day retention
- `flock` prevents parallel execution
- Each profile is processed independently
- Reports before/after stats

## Requirements

- **Linux** (requires GNU grep with PCRE, flock, du -b)
- Hermes Agent installed
- Bash 4+
- Python 3 (for SQLite operations — comes with Hermes)

## License

MIT

---

> A project by [NeiroHost.ru](https://neirohost.ru) — AI-agent hosting powered by Hermes and OpenClaw
