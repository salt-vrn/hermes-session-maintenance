#!/usr/bin/env bash
# session-maintenance.sh — Monthly Hermes session cleanup
#
# What it does:
#   1. Closes zombie sessions (ended_at IS NULL, older than 1 day)
#   2. Prunes ended sessions older than 7 days (messages + FTS cascade)
#   3. VACUUMs each state.db to reclaim disk space
#
# Safe by design:
#   - Only touches sessions with ended_at IS NULL AND started_at < 1 day ago
#   - Active sessions (< 1 day old) are never touched
#   - prune only affects ended sessions older than 7 days
#   - Each profile is processed independently
#   - Reports before/after stats
#   - flock prevents parallel execution
#
# Usage: bash ~/.hermes/scripts/session-maintenance.sh

set -euo pipefail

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
REPORT=""

log() { REPORT+="$(date '+%H:%M:%S') $*\n"; }

process_profile() {
    local name="$1"
    local db_path="$2"

    if [ ! -f "$db_path" ]; then
        return
    fi

    local size_before
    size_before=$(du -b "$db_path" | awk '{print $1}')

    # Step 1: Close zombie sessions (safe: parameters via sys.argv)
    local zombies
    zombies=$(python3 -c "
import sqlite3, time, sys
db_path = sys.argv[1]
days_zombie = int(sys.argv[2])
conn = sqlite3.connect(db_path)
cutoff = time.time() - (days_zombie * 86400)
cur = conn.cursor()
cur.execute('SELECT count(*) FROM sessions WHERE ended_at IS NULL AND started_at < ?', (cutoff,))
count = cur.fetchone()[0]
if count > 0:
    cur.execute('UPDATE sessions SET ended_at = started_at + 3600 WHERE ended_at IS NULL AND started_at < ?', (cutoff,))
    conn.commit()
conn.close()
print(count)
" "$db_path" "$DAYS_ZOMBIE")

    # Step 2: Prune old sessions
    local pruned_output
    pruned_output=$(hermes -p "$name" sessions prune --older-than "$DAYS_PRUNE" --yes 2>&1 || true)
    local pruned
    pruned=$(echo "$pruned_output" | grep -oP '(?<=Pruned )\d+' || echo "0")

    # Step 3: VACUUM (safe: parameter via sys.argv)
    python3 -c "
import sqlite3, sys
conn = sqlite3.connect(sys.argv[1])
conn.execute('VACUUM')
conn.close()
" "$db_path"

    local size_after
    size_after=$(du -b "$db_path" | awk '{print $1}')
    local freed=$(( (size_before - size_after) / 1024 / 1024 ))
    # Guard against negative values (VACUUM can increase file size slightly)
    if [ "$freed" -lt 0 ]; then
        freed=0
    fi

    # Remaining stats (safe: parameter via sys.argv)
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

    log "  $name: zombies=$zombies pruned=$pruned freed=${freed}MB remaining=$stats"
}

log "=== Session Maintenance Start ==="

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

# Output report
printf '%b' "$REPORT"
