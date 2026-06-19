#!/usr/bin/env bash
# session-maintenance.sh — Monthly Hermes session cleanup
#
# What it does:
#   1. Closes zombie sessions (ended_at IS NULL, older than 1 day)
#   2. Prunes ended sessions older than 7 days (messages + FTS cascade)
#   3. Backs up state.db
#   4. VACUUMs each state.db to reclaim disk space
#
# Safe by design:
#   - Only touches sessions with ended_at IS NULL AND started_at < 1 day ago
#   - Active sessions (< 1 day old) are never touched
#   - prune only affects ended sessions older than 7 days
#   - Each profile is processed independently
#   - Reports before/after stats
#   - flock prevents parallel execution
#   - Backup before VACUUM
#   - Dry-run mode (--dry-run)
#
# ⚠️  VACUUM requires exclusive lock on the database.
#     If the gateway is writing, VACUUM will fail with "database is locked".
#     For maximum safety, stop the gateway before running, or schedule
#     during low-activity hours (e.g., 04:00).
#
# Usage:
#   bash ~/.hermes/scripts/session-maintenance.sh           # normal run
#   bash ~/.hermes/scripts/session-maintenance.sh --dry-run # preview only
#
# Platform: Linux only (requires GNU grep, flock, du -b)

set -euo pipefail

# --- Parse arguments ---
DRY_RUN=false
for arg in "$@"; do
    case "$arg" in
        --dry-run) DRY_RUN=true ;;
    esac
done

# --- Dependency checks ---
command -v hermes >/dev/null 2>&1 || { echo "ERROR: hermes not found in PATH"; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "ERROR: python3 not found in PATH"; exit 1; }

# --- Prevent parallel execution ---
LOCKFILE="/tmp/session-maintenance.lock"
exec 200>"$LOCKFILE"
if ! flock -n 200; then
    echo "ERROR: Another instance is running (lock: $LOCKFILE)"
    exit 1
fi

HERMES_HOME="${HERMES_HOME:-$HOME/.hermes}"
DAYS_ZOMBIE=1
DAYS_PRUNE=7
BACKUP_DIR="$HERMES_HOME/backups"

log() {
    local msg
    msg="$(date '+%H:%M:%S') $*"
    echo "$msg"
}

process_profile() {
    local name="$1"
    local db_path="$2"

    if [ ! -f "$db_path" ]; then
        return
    fi

    local size_before
    size_before=$(du -b "$db_path" | awk '{print $1}')

    # Sanity check: verify started_at looks like unix seconds (not ms or ISO)
    local time_format_ok
    time_format_ok=$(python3 -c "
import sqlite3, sys
conn = sqlite3.connect(sys.argv[1])
cur = conn.cursor()
# Check a recent session — started_at should be ~1.7 billion (unix seconds)
# If it's >10^12, it's milliseconds. If it's a string, it's ISO.
cur.execute('SELECT started_at FROM sessions ORDER BY started_at DESC LIMIT 1')
row = cur.fetchone()
conn.close()
if row is None or row[0] is None:
    print('empty')
elif isinstance(row[0], str):
    print('iso_string')
elif row[0] > 10**12:
    print('milliseconds')
else:
    print('ok')
" "$db_path" || echo "error")

    if [ "$time_format_ok" = "empty" ]; then
        log "  $name: no sessions found, skipping"
        return
    elif [ "$time_format_ok" != "ok" ]; then
        log "  $name: WARNING — started_at format is '$time_format_ok' (expected unix seconds). Skipping to avoid data corruption."
        return
    fi

    # Step 1: Close zombie sessions
    # NOTE: We use direct SQL because hermes CLI has no "close zombie" command.
    # This is safe with WAL mode for concurrent reads, but the UPDATE may
    # briefly lock the database.
    local zombies
    if [ "$DRY_RUN" = true ]; then
        zombies=$(python3 -c "
import sqlite3, time, sys
conn = sqlite3.connect(sys.argv[1])
cutoff = time.time() - (int(sys.argv[2]) * 86400)
cur = conn.cursor()
cur.execute('SELECT count(*) FROM sessions WHERE ended_at IS NULL AND started_at < ?', (cutoff,))
count = cur.fetchone()[0]
conn.close()
print(count)
" "$db_path" "$DAYS_ZOMBIE")
        log "  $name: [DRY-RUN] would close $zombies zombie sessions"
    else
        zombies=$(python3 -c "
import sqlite3, time, sys
conn = sqlite3.connect(sys.argv[1])
cutoff = time.time() - (int(sys.argv[2]) * 86400)
cur = conn.cursor()
cur.execute('SELECT count(*) FROM sessions WHERE ended_at IS NULL AND started_at < ?', (cutoff,))
count = cur.fetchone()[0]
if count > 0:
    # Use started_at (not +3600) — we don't know the real end time
    cur.execute('UPDATE sessions SET ended_at = started_at WHERE ended_at IS NULL AND started_at < ?', (cutoff,))
    conn.commit()
conn.close()
print(count)
" "$db_path" "$DAYS_ZOMBIE")
    fi

    # Step 2: Prune old sessions (via CLI — app-aware, safe)
    local pruned=0
    if [ "$DRY_RUN" = true ]; then
        log "  $name: [DRY-RUN] would prune ended sessions older than $DAYS_PRUNE days"
    else
        local pruned_output
        pruned_output=$(hermes -p "$name" sessions prune --older-than "$DAYS_PRUNE" --yes 2>&1 || true)
        pruned=$(echo "$pruned_output" | grep -oP '(?<=Pruned )\d+' || echo "0")
    fi

    # Step 3: Backup + VACUUM
    if [ "$DRY_RUN" = true ]; then
        log "  $name: [DRY-RUN] would backup and VACUUM ($(( size_before / 1024 / 1024 ))MB)"
    else
        # Backup before VACUUM
        mkdir -p "$BACKUP_DIR"
        local backup_name="${name}-$(date '+%Y%m%d-%H%M%S').db"
        cp "$db_path" "$BACKUP_DIR/$backup_name"

        # VACUUM requires exclusive lock — will fail if gateway is actively writing
        python3 -c "
import sqlite3, sys
conn = sqlite3.connect(sys.argv[1])
conn.execute('VACUUM')
conn.close()
" "$db_path"

        # Clean up backups older than 30 days
        find "$BACKUP_DIR" -name "*.db" -mtime +30 -delete 2>/dev/null || true
    fi

    local size_after
    size_after=$(du -b "$db_path" | awk '{print $1}')
    local freed=$(( (size_before - size_after) / 1024 / 1024 ))
    if [ "$freed" -lt 0 ]; then
        freed=0
    fi

    # Remaining stats
    local stats
    stats=$(python3 -c "
import sqlite3, sys
conn = sqlite3.connect(sys.argv[1])
cur = conn.cursor()
cur.execute('SELECT count(*) FROM sessions')
s = cur.fetchone()[0]
cur.execute('SELECT count(*) FROM messages')
m = cur.fetchone()[0]
conn.close()
print(f'{s} sessions, {m} messages')
" "$db_path")

    if [ "$DRY_RUN" = true ]; then
        log "  $name: [DRY-RUN] current state: $stats"
    else
        log "  $name: zombies=$zombies pruned=$pruned freed=${freed}MB remaining=$stats"
    fi
}

log "=== Session Maintenance Start ===${DRY_RUN:+ (DRY-RUN)}"

# Discover profiles
PROFILES=()

# Default profile
DEFAULT_DB="$HERMES_HOME/state.db"
if [ -f "$DEFAULT_DB" ]; then
    PROFILES+=("default|$DEFAULT_DB")
fi

# Named profiles
for profile_dir in "$HERMES_HOME"/profiles/*/; do
    [ -d "$profile_dir" ] || continue
    pname=$(basename "$profile_dir")
    pdb="$profile_dir/state.db"
    if [ -f "$pdb" ]; then
        PROFILES+=("$pname|$pdb")
    fi
done

for entry in "${PROFILES[@]}"; do
    IFS='|' read -r name db <<< "$entry"
    process_profile "$name" "$db"
done

log "=== Session Maintenance Done ==="
