
-- Create the 'staging' schema for cleaned and feature-engineered data
CREATE SCHEMA IF NOT EXISTS staging;

-- Create the cleaned measurements table with derived network metrics
CREATE TABLE IF NOT EXISTS staging.ping_cleaned (
    measurement_key VARCHAR(128) PRIMARY KEY,
    prb_id INT NOT NULL,
    measured_at TIMESTAMP NOT NULL,
    dst_addr VARCHAR(64),
    packet_loss_pct DOUBLE PRECISION,
    rtt_min DOUBLE PRECISION,
    rtt_avg DOUBLE PRECISION,
    rtt_max DOUBLE PRECISION,
    jitter_ms DOUBLE PRECISION
);

-- Stored procedure that transforms new raw records and appends them to staging.ping_cleaned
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
        rtt_min,
        rtt_avg,
        rtt_max,
        (rtt_max - rtt_min) AS jitter_ms
    FROM raw.ping_measurements
    WHERE rtt_avg BETWEEN 0.1 AND 5000.0
    ON CONFLICT (measurement_key) DO NOTHING;
END;
$$;
