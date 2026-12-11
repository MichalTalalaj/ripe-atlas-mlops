#!/usr/bin/env bash
set -euo pipefail

# Re-fetch 15-minute blocks that are missing in raw.ping_measurements (e.g. after the VM was paused or offline).
# Usage: 05_backfill.sh [HOURS]   - look back HOURS (default 24); RIPE Atlas keeps results, so old blocks can be fetched later.
# Run it under the pipeline lock so it never overlaps the 15-minute cron job:
#   flock /tmp/ripe_pipeline.lock /app/scripts/05_backfill.sh
HOURS="${1:-24}"
SCRIPTS="$(cd "$(dirname "$0")" && pwd)"
MIN_ROWS=100   # a healthy panel block has ~1100 rows; fewer means missing or incomplete

# Block starts (epoch, UTC) in the window with fewer than MIN_ROWS raw rows.
# The two newest blocks are skipped: the current one is incomplete and the last one belongs to the regular cron run.
MISSING=$(psql -v ON_ERROR_STOP=1 -At -c "
    SELECT extract(epoch FROM b)::bigint
    FROM generate_series(
             date_bin('15 minutes', (now() AT TIME ZONE 'UTC') - interval '${HOURS} hours', TIMESTAMP '2000-01-01'),
             date_bin('15 minutes', (now() AT TIME ZONE 'UTC'), TIMESTAMP '2000-01-01') - interval '30 minutes',
             interval '15 minutes') AS b
    WHERE NOT EXISTS (
        SELECT 1 FROM raw.ping_measurements r
        WHERE r.measured_at >= b AND r.measured_at < b + interval '15 minutes'
        HAVING count(*) >= ${MIN_ROWS})
    ORDER BY 1;")

if [ -z "$MISSING" ]; then
    echo "[$(date -u)] Backfill: no missing blocks in the last ${HOURS} h"
    exit 0
fi

echo "[$(date -u)] Backfill: $(wc -l <<< "$MISSING") missing blocks in the last ${HOURS} h"
for start in $MISSING; do
    # 01_fetch_ripe.sh fetches the block that ends just before FETCH_AT
    if ! FETCH_AT=$((start + 900)) "$SCRIPTS/01_fetch_ripe.sh"; then
        echo "[$(date -u)] Backfill: fetch failed for block $(date -u -d "@$start" '+%F %H:%M'), skipping"
        continue
    fi
    "$SCRIPTS/02_load_to_pg.sh" > /dev/null
done

"$SCRIPTS/03_run_transforms.sh"
echo "[$(date -u)] Backfill done"
