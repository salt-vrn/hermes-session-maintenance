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
#
# Usage: bash ~/.hermes/scripts/session-maintenance.sh

set -euo pipefail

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

    # Step 1: Close zombie sessions
    local zombies
    zombies=$(python3 -c "
import sqlite3, time
conn = sqlite3.connect('$db_path')
cutoff = time.time() - ($DAYS_ZOMBIE * 86400)
cur = conn.cursor()
cur.execute('SELECT count(*) FROM sessions WHERE ended_at IS NULL AND started_at < ?', (cutoff,))
count = cur.fetchone()[0]
if count > 0:
    cur.execute('UPDATE sessions SET ended_at = started_at + 3600 WHERE ended_at IS NULL AND started_at < ?', (cutoff,))
    conn.commit()
conn.close()
print(count)
")

    # Step 2: Prune old sessions
    local pruned
    pruned=$(hermes -p "$name" sessions prune --older-than "$DAYS_PRUNE" --yes 2>&1 | grep -oP '\d+' || echo "0")

    # Step 3: VACUUM
    python3 -c "
import sqlite3
conn = sqlite3.connect('$db_path')
conn.execute('VACUUM')
conn.close()
" 2>/dev/null

    local size_after
    size_after=$(du -b "$db_path" | awk '{print $1}')
    local freed=$(( (size_before - size_after) / 1024 / 1024 ))

    # Remaining stats
    local stats
    stats=$(python3 -c "
import sqlite3
conn = sqlite3.connect('$db_path')
cur = conn.cursor()
cur.execute('SELECT count(*) FROM sessions')
s = cur.fetchone()[0]
cur.execute('SELECT count(*) FROM messages')
m = cur.fetchone()[0]
conn.close()
print(f'{s} sessions, {m} messages')
")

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
echo -e "$REPORT"
