---
name: hermes-session-maintenance
description: "Use when sessions accumulate and memory/Disk usage grows. Monthly cleanup: close zombie sessions, prune old sessions, VACUUM state.db. Runs as a no-agent cron script — no LLM tokens spent."
version: 1.2.0
author: salt-vrn
license: MIT
platforms: [linux]
metadata:
  hermes:
    tags: [sessions, maintenance, cleanup, cron, memory, vacuum, sqlite]
    related_skills: [hermes-agent, hermes-administration]
---

# Session Maintenance — Hermes Agent

## Overview

Hermes stores every session and message in `state.db` (SQLite). Over months of use, the database grows — zombie sessions (never closed), old messages, and FTS indexes consume RAM and disk. This skill provides a battle-tested script that closes zombies, prunes old sessions, and reclaims disk space — all without spending a single LLM token.

**The problem it solves:**
- Agents accumulate sessions indefinitely
- FTS5 indexes grow with every message
- Zombie sessions (ended_at IS NULL) leak memory
- SQLite never releases pages without VACUUM

## When to Use

- Your agent's memory usage is climbing month over month
- You see zombie sessions in `hermes sessions list` (no ended_at)
- state.db is larger than expected for your usage
- You want a maintenance cron that runs silently without an LLM

**Don't use for:**
- Real-time session monitoring (use `hermes sessions list`)
- Deleting specific sessions (use `hermes sessions prune`)
- Debugging session state (use `hermes sessions inspect`)

## What the Script Does

For **each profile** (default + all named profiles):

### Step 1: Close Zombie Sessions

Zombie sessions are sessions where `ended_at IS NULL` and `started_at` is older than 1 day. These sessions were never properly closed — the gateway crashed, the agent was killed mid-session, or a network interruption dropped the connection.

The script sets `ended_at = started_at` — we don't know the real end time, so we use the start time rather than fabricating a duration.

```sql
UPDATE sessions
SET ended_at = started_at
WHERE ended_at IS NULL
  AND started_at < (now - 86400)
```

> ⚠️ Direct SQL is used because `hermes` CLI has no "close zombie sessions" command. This is safe with WAL mode for concurrent reads, but the UPDATE may briefly lock the database.

**Why 1 day?** Active sessions under 24 hours old might genuinely still be running. The threshold avoids closing a long-running task.

### Step 2: Prune Old Ended Sessions

Removes completed sessions older than 7 days using the built-in `hermes sessions prune` command. This cascades to messages and FTS indexes.

```bash
hermes -p "$PROFILE" sessions prune --older-than 7 --yes
```

**Why 7 days?** Enough history for debugging recent issues, old enough to prevent unbounded growth.

### Step 3: Backup + VACUUM

Before VACUUM, the script creates a timestamped backup of state.db in `$HERMES_HOME/backups/`. Backups older than 30 days are automatically cleaned up.

> ⚠️ **VACUUM requires exclusive lock.** If the gateway is actively writing, VACUUM will fail with `database is locked`. Schedule during low-activity hours (e.g., 04:00) when agents are idle — VACUUM takes seconds on small databases. The script creates a backup before VACUUM as a safety net. If VACUUM fails, data is safe — retry next month.

```sql
VACUUM
```

### Step 4: Time Format Sanity Check

Before modifying any data, the script verifies that `started_at` contains unix seconds (not milliseconds or ISO strings). If the format is unexpected, the profile is skipped with a warning — preventing silent data corruption.

### Dry-Run Mode

Run with `--dry-run` to preview what would be changed without modifying anything:

```bash
bash ~/.hermes/scripts/session-maintenance.sh --dry-run
```

### Report

The script outputs a summary per profile:

```
=== Session Maintenance Start ===
  default: zombies=3 pruned=12 freed=45MB remaining=150 sessions, 8420 messages
  frame: zombies=0 pruned=2 freed=8MB remaining=45 sessions, 2100 messages
=== Session Maintenance Done ===
```

## Installation

### 1. Copy the script

```bash
mkdir -p ~/.hermes/scripts
cp scripts/session-maintenance.sh ~/.hermes/scripts/
chmod +x ~/.hermes/scripts/session-maintenance.sh
```

### 2. Test manually

```bash
bash ~/.hermes/scripts/session-maintenance.sh
```

### 3. Schedule as a cron job (recommended)

Use Hermes built-in cron (no system crontab needed):

```
/cron create
```

Or via the agent:

> "Create a monthly cron job to run session-maintenance.sh on the 1st at 04:00"

**Recommended schedule:** `0 4 1 * *` — 1st of each month at 04:00 (low-traffic hours).

**Cron job settings:**
- `script: session-maintenance.sh`
- `no_agent: true` (no LLM tokens needed)
- `deliver: origin` (send report to your chat)

### 4. Alternative: system crontab

```bash
crontab -e
# Add:
0 4 1 * * /bin/bash ~/.hermes/scripts/session-maintenance.sh >> ~/.hermes/cron/output/session-maintenance.log 2>&1
```

## Configuration

Edit the top of the script to adjust thresholds:

```bash
DAYS_ZOMBIE=1    # Close sessions older than N days with no ended_at
DAYS_PRUNE=7     # Delete ended sessions older than N days
```

**Conservative (less aggressive cleanup):**
```bash
DAYS_ZOMBIE=3
DAYS_PRUNE=30
```

**Aggressive (tight memory management):**
```bash
DAYS_ZOMBIE=1
DAYS_PRUNE=3
```

## How It Discovers Profiles

The script automatically finds all profiles:

1. **Default profile:** `$HERMES_HOME/state.db`
2. **Named profiles:** `$HERMES_HOME/profiles/*/state.db`

No configuration needed — new profiles are picked up automatically.

## Security & Reliability

The script follows defensive bash practices:

- **No Python code injection** — all variables (`db_path`, `DAYS_ZOMBIE`) are passed via `sys.argv`, not interpolated into Python strings. Paths with quotes or special characters are safe.
- **flock** — prevents parallel execution. Two concurrent VACUUMs on the same SQLite file can cause corruption. The script acquires `/tmp/session-maintenance.lock` or exits immediately.
- **Dependency checks** — `hermes` and `python3` are verified with `command -v` before any work begins. No silent failures.
- **Safe prune parsing** — uses `(?<=Pruned )\d+` lookbehind to extract only the count, not arbitrary numbers from the output.
- **Non-negative freed** — guards against VACUUM increasing file size (rare but possible with fill factor).
- **printf '%b'** — instead of `echo -e` for portable escape sequence handling.

## Common Pitfalls

1. **VACUUM requires exclusive lock.** If the gateway is writing to state.db, VACUUM will fail with `database is locked`. Schedule during low-activity hours (e.g., 04:00). The script creates a backup before VACUUM as a safety net. If VACUUM fails — data is safe, retry next month.

2. **Running while the gateway is active.** The UPDATE for zombie sessions uses WAL-compatible writes (brief lock, not exclusive). VACUUM is the risky part — see pitfall #1.

3. **Pruning too aggressively.** If you set `DAYS_PRUNE=1`, you'll lose all session history. Start with 7 days, adjust based on your needs.

3. **Expecting immediate memory relief.** VACUUM reclaims *disk* space. RAM relief comes from the gateway not loading pruned sessions into its working set. Restart the gateway after cleanup for maximum effect.

4. **Forgetting to make the script executable.** `chmod +x` is required, otherwise `bash script.sh` works but direct execution fails.

5. **Multiple Hermes installations.** If you have Hermes installed in both `~/.hermes` and another location, ensure `HERMES_HOME` is set correctly in the script.

6. **hermes not in PATH.** The script checks for `hermes` at startup, but if it's installed in a non-standard location, symlink it or adjust PATH before running.

7. **Parallel execution.** The script uses flock — if you see "Another instance is running", wait for it to finish or remove `/tmp/session-maintenance.lock` if you're sure no other instance is active.

## Verification Checklist

- [ ] Script runs without errors: `bash ~/.hermes/scripts/session-maintenance.sh`
- [ ] Report shows per-profile stats (zombies, pruned, freed)
- [ ] Cron job is scheduled: `/cron list`
- [ ] `no_agent: true` is set (no LLM tokens consumed)
- [ ] Next run date is correct
- [ ] state.db size decreased after first run (compare with `du -h ~/.hermes/state.db`)

## One-Shot Recipes

### Manual cleanup right now

```bash
bash ~/.hermes/scripts/session-maintenance.sh
```

### Check what would be cleaned (dry run)

```python
import sqlite3, time

db = sqlite3.connect('/root/.hermes/state.db')
cutoff_zombie = time.time() - 86400
cutoff_prune = time.time() - (7 * 86400)

zombies = db.execute(
    'SELECT count(*) FROM sessions WHERE ended_at IS NULL AND started_at < ?',
    (cutoff_zombie,)
).fetchone()[0]

prunable = db.execute(
    'SELECT count(*) FROM sessions WHERE ended_at IS NOT NULL AND ended_at < ?',
    (cutoff_prune,)
).fetchone()[0]

db_size = db.execute('SELECT page_count * page_size FROM pragma_page_count(), pragma_page_size()').fetchone()[0]

print(f"Zombie sessions to close: {zombies}")
print(f"Ended sessions to prune: {prunable}")
print(f"Current DB size: {db_size / 1024 / 1024:.1f} MB")
```

### Force VACUUM only (without cleanup)

```bash
python3 -c "
import sqlite3
conn = sqlite3.connect('$HOME/.hermes/state.db')
conn.execute('VACUUM')
conn.close()
print('VACUUM complete')
"
```
