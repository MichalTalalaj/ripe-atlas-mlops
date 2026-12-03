CREATE SCHEMA IF NOT EXISTS analytics;

CREATE OR REPLACE VIEW analytics.ml_network_degradation AS
WITH probe_stats AS (
    SELECT
        prb_id,
        PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY rtt_avg) AS median_rtt,
        PERCENTILE_CONT(0.9) WITHIN GROUP (ORDER BY jitter_ms) AS p90_jitter
    FROM staging.ping_cleaned
    GROUP BY prb_id
)
SELECT
    s.measurement_key,
    s.prb_id,
    s.dst_addr,
    s.measured_at,
    EXTRACT(HOUR FROM s.measured_at) AS hour_of_day,
    EXTRACT(DOW FROM s.measured_at) AS day_of_week,
    s.rtt_min,
    s.rtt_avg,
    s.jitter_ms,
    s.packet_loss_pct,
    p.median_rtt AS probe_baseline_rtt,
    (s.rtt_avg / NULLIF(p.median_rtt, 0)) AS rtt_ratio_to_baseline,
    CASE
        WHEN s.packet_loss_pct > 0 OR s.jitter_ms > GREATEST(p.p90_jitter, 15.0) THEN 1
        ELSE 0
    END AS is_degraded
FROM staging.ping_cleaned s
JOIN probe_stats p ON s.prb_id = p.prb_id;
