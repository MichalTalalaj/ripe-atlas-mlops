-- V4: 15-minute block features and a "next block degraded" label.
--
-- Why this migration:
--  * V3 labelled a single ping using features from that same ping (rtt_avg/rtt_min determine jitter = rtt_max - rtt_min),
--    so the model reconstructed the label instead of predicting anything (target leakage).
--  * V3 probe baselines (median RTT, p90 jitter) were computed over the whole history, including the test period (look-ahead).
--  * Staging dropped pings with 100% packet loss (RIPE reports RTT = -1), i.e. exactly the outages we want to predict.
--
-- What changes:
--  1. staging.refresh_staging() also keeps 100%-loss pings, with RTT columns set to NULL.
--  2. analytics.probe_blocks (materialized view): one row per probe per 15-minute block (the ingestion unit, 3-4 pings).
--  3. analytics.ml_block_features (view): baselines from the PREVIOUS 24 h only, lag features from the previous hour,
--     current-block state, and the label next_block_degraded (state of the following 15-minute block).
--     A block is degraded when any packet was lost or max jitter exceeds max(15 ms, mean + 2*std of the probe's
--     past-24h block jitter). (Postgres cannot use percentile_cont as a sliding window, so mean + 2*std replaces p90.)
-- V3's view analytics.ml_network_degradation is left in place so the baseline experiment stays reproducible.

-- 1. Staging: keep total-loss pings ------------------------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE staging.refresh_staging()
LANGUAGE plpgsql
AS $$
BEGIN
    INSERT INTO staging.ping_cleaned (
        measurement_key, prb_id, measured_at, dst_addr,
        packet_loss_pct, rtt_min, rtt_avg, rtt_max, jitter_ms
    )
    SELECT
        md5(msm_id::text || '_' || prb_id::text || '_' || measured_at::text),
        prb_id,
        measured_at,
        dst_addr,
        CASE WHEN sent > 0 THEN ((sent - rcvd)::DOUBLE PRECISION / sent) * 100.0 ELSE 0 END,
        CASE WHEN rcvd > 0 THEN rtt_min END,             -- RTT is unknown (-1) when nothing came back
        CASE WHEN rcvd > 0 THEN rtt_avg END,
        CASE WHEN rcvd > 0 THEN rtt_max END,
        CASE WHEN rcvd > 0 THEN rtt_max - rtt_min END
    FROM raw.ping_measurements
    WHERE (rcvd > 0 AND rtt_avg BETWEEN 0.1 AND 5000.0)  -- valid replies, outliers removed (as in V2)
       OR (rcvd = 0 AND sent > 0)                        -- NEW: 100% packet loss
    ON CONFLICT (measurement_key) DO NOTHING;
END;
$$;

CREATE INDEX IF NOT EXISTS idx_staging_probe_time ON staging.ping_cleaned (prb_id, measured_at);

-- 2. One row per probe per 15-minute block ------------------------------------------------------------------------------
CREATE MATERIALIZED VIEW IF NOT EXISTS analytics.probe_blocks AS
SELECT
    prb_id,
    date_bin('15 minutes', measured_at, TIMESTAMP '2000-01-01') AS block_start,
    COUNT(*)                                                    AS n_pings,
    AVG(packet_loss_pct)                                        AS loss_pct,
    BOOL_OR(packet_loss_pct > 0)                                AS any_loss,
    SUM((packet_loss_pct >= 100)::INT)                          AS full_loss_pings,
    MIN(rtt_min)                                                AS rtt_min,
    AVG(rtt_avg)                                                AS rtt_avg,
    MAX(rtt_avg)                                                AS rtt_avg_max,
    PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY rtt_avg)        AS rtt_median,
    MAX(jitter_ms)                                              AS jitter_max,
    AVG(jitter_ms)                                              AS jitter_mean
FROM staging.ping_cleaned
GROUP BY 1, 2;

CREATE UNIQUE INDEX IF NOT EXISTS idx_probe_blocks_pk ON analytics.probe_blocks (prb_id, block_start);

-- 3. Features (past only) + label (next block) ---------------------------------------------------------------------------
CREATE OR REPLACE VIEW analytics.ml_block_features AS
WITH hist AS (
    -- Probe baselines from the previous 24 hours; the current block is excluded
    SELECT
        b.*,
        COUNT(*)                OVER past24 AS n_past_blocks,
        MIN(rtt_min)            OVER past24 AS base_rtt_min_24h,
        AVG(rtt_median)         OVER past24 AS base_rtt_median_24h,
        AVG(jitter_max)         OVER past24 AS base_jitter_mean_24h,
        STDDEV_SAMP(jitter_max) OVER past24 AS base_jitter_std_24h
    FROM analytics.probe_blocks b
    WINDOW past24 AS (PARTITION BY prb_id ORDER BY block_start
                      RANGE BETWEEN INTERVAL '24 hours' PRECEDING AND INTERVAL '15 minutes' PRECEDING)
),
labelled AS (
    SELECT
        h.*,
        GREATEST(15.0, COALESCE(base_jitter_mean_24h + 2 * base_jitter_std_24h, 15.0)) AS jitter_threshold
    FROM hist h
),
state AS (
    SELECT
        l.*,
        CASE WHEN any_loss OR jitter_max > jitter_threshold THEN 1 ELSE 0 END AS is_degraded
    FROM labelled l
),
lagged AS (
    SELECT
        s.*,
        COUNT(*)            OVER prev1h AS n_blocks_prev_1h,
        SUM(is_degraded)    OVER prev1h AS degraded_blocks_prev_1h,
        SUM(any_loss::INT)  OVER prev1h AS loss_blocks_prev_1h,
        AVG(rtt_median)     OVER prev1h AS rtt_median_prev_1h,
        LEAD(is_degraded)   OVER nxt    AS next_is_degraded,
        LEAD(block_start)   OVER nxt    AS next_block_start
    FROM state s
    WINDOW prev1h AS (PARTITION BY prb_id ORDER BY block_start
                      RANGE BETWEEN INTERVAL '1 hour' PRECEDING AND INTERVAL '15 minutes' PRECEDING),
           nxt    AS (PARTITION BY prb_id ORDER BY block_start)
)
SELECT
    prb_id,
    block_start,
    EXTRACT(HOUR FROM block_start)::INT                   AS hour_of_day,
    EXTRACT(DOW  FROM block_start)::INT                   AS day_of_week,
    -- current block
    n_pings, loss_pct, full_loss_pings,
    rtt_min, rtt_avg, rtt_avg_max, rtt_median, jitter_max, jitter_mean,
    is_degraded,
    -- past-24h baselines and ratios
    n_past_blocks,
    base_rtt_min_24h, base_rtt_median_24h, base_jitter_mean_24h, base_jitter_std_24h,
    rtt_median / NULLIF(base_rtt_median_24h, 0)           AS rtt_ratio_to_baseline,
    rtt_min - base_rtt_min_24h                            AS rtt_min_excess,
    jitter_max / NULLIF(base_jitter_mean_24h, 0)          AS jitter_ratio_to_baseline,
    -- previous hour
    COALESCE(n_blocks_prev_1h, 0)                         AS n_blocks_prev_1h,
    COALESCE(degraded_blocks_prev_1h, 0)                  AS degraded_blocks_prev_1h,
    COALESCE(loss_blocks_prev_1h, 0)                      AS loss_blocks_prev_1h,
    rtt_median_prev_1h,
    -- label: state of the immediately following block (NULL if that block is missing or not yet ingested)
    CASE WHEN next_block_start = block_start + INTERVAL '15 minutes'
         THEN next_is_degraded END                        AS next_block_degraded
FROM lagged;
