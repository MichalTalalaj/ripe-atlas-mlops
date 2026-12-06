CREATE SCHEMA IF NOT EXISTS raw;

-- Create main table for RIPE atlas ping results
CREATE TABLE IF NOT EXISTS raw.ping_measurements (
    id SERIAL PRIMARY KEY,
    msm_id INT NOT NULL,
    prb_id INT NOT NULL,
    measured_at TIMESTAMP NOT NULL,
    dst_addr VARCHAR(64),
    sent INT,
    rcvd INT,
    rtt_min DOUBLE PRECISION,
    rtt_avg DOUBLE PRECISION,
    rtt_max DOUBLE PRECISION,
    ingested_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    UNIQUE (msm_id, prb_id, measured_at)
);

-- Speed up time-based queries and filtering on measured_at
CREATE INDEX IF NOT EXISTS idx_raw_measured_at ON raw.ping_measurements(measured_at);
