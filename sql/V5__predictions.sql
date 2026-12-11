-- V5: model predictions and their outcomes.
--
-- Why this migration:
--  * The trained model (models/model.pkl, versioned with DVC) now scores the newest 15-minute block every 15 minutes
--    (src/predict.py, run by cron). Predictions must be stored to be monitored and shown on the dashboard.
--  * The outcome of a prediction is only known one block later, so outcomes are joined in a view instead of stored.
--
-- What changes:
--  1. analytics.predictions: one row per probe, scored block and model version (model_version = md5 of models/model.pkl,
--     the same hash DVC records in dvc.lock, so every prediction can be traced back to its model and training data).
--  2. analytics.prediction_outcomes (view): each prediction next to the persistence baseline (current block state)
--     and the actual state of the predicted block (NULL until that block has been ingested).

CREATE TABLE IF NOT EXISTS analytics.predictions (
    prb_id             INT              NOT NULL,
    block_start        TIMESTAMP        NOT NULL,  -- block whose features were used
    target_block_start TIMESTAMP        NOT NULL,  -- block being predicted (block_start + 15 minutes)
    probability        DOUBLE PRECISION NOT NULL,
    predicted_degraded SMALLINT         NOT NULL,
    threshold          DOUBLE PRECISION NOT NULL,
    model_version      TEXT             NOT NULL,
    predicted_at       TIMESTAMP        NOT NULL DEFAULT (now() AT TIME ZONE 'UTC'),
    PRIMARY KEY (prb_id, block_start, model_version)
);

CREATE INDEX IF NOT EXISTS idx_predictions_target ON analytics.predictions (target_block_start);

CREATE OR REPLACE VIEW analytics.prediction_outcomes AS
SELECT
    p.prb_id,
    p.block_start,
    p.target_block_start,
    p.probability,
    p.predicted_degraded,
    p.threshold,
    p.model_version,
    p.predicted_at,
    f.is_degraded         AS current_degraded,   -- persistence baseline: "next block = current block"
    f.next_block_degraded AS actual_degraded     -- NULL until the predicted block has been ingested
FROM analytics.predictions p
JOIN analytics.ml_block_features f
  ON f.prb_id = p.prb_id AND f.block_start = p.block_start;
