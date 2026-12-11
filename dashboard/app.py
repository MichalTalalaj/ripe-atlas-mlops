"""RIPE Atlas network degradation dashboard (starter version - extend me).

Reads the warehouse directly (PGHOST/PGUSER/PGPASSWORD/PGDATABASE). Main sources:
  analytics.probe_blocks         one row per probe per 15-minute block
  analytics.ml_block_features    features + is_degraded / next_block_degraded
  analytics.prediction_outcomes  model predictions next to the persistence baseline and the actual outcome
"""
import pandas as pd
import psycopg2
import streamlit as st

st.set_page_config(page_title="RIPE Atlas degradation", layout="wide")


@st.cache_data(ttl=60)
def query(sql: str) -> pd.DataFrame:
    with psycopg2.connect("") as conn, conn.cursor() as cur:
        cur.execute(sql)
        return pd.DataFrame(cur.fetchall(), columns=[c.name for c in cur.description])


def scores(y_true: pd.Series, y_pred: pd.Series) -> dict:
    tp = int(((y_pred == 1) & (y_true == 1)).sum())
    fp = int(((y_pred == 1) & (y_true == 0)).sum())
    fn = int(((y_pred == 0) & (y_true == 1)).sum())
    precision = tp / (tp + fp) if tp + fp else 0.0
    recall = tp / (tp + fn) if tp + fn else 0.0
    f1 = 2 * precision * recall / (precision + recall) if precision + recall else 0.0
    return {"precision": precision, "recall": recall, "f1": f1}


st.title("RIPE Atlas: network degradation in the next 15 minutes")

try:
    status = query("""
        SELECT (SELECT max(block_start) FROM analytics.probe_blocks)        AS latest_block,
               (SELECT max(predicted_at) FROM analytics.predictions)         AS last_prediction,
               (SELECT count(DISTINCT model_version) FROM analytics.predictions) AS models
    """).iloc[0]
except psycopg2.Error as exc:
    st.error(f"Cannot read the warehouse: {exc}")
    st.stop()

if pd.isna(status["last_prediction"]):
    st.warning("No predictions yet. Train a model (`make train`) and run `make predict`.")
    st.stop()

# --- Latest block -----------------------------------------------------------------------------------------------------
latest = query("""
    SELECT prb_id, probability, predicted_degraded, current_degraded, threshold, model_version
    FROM analytics.prediction_outcomes
    WHERE block_start = (SELECT max(block_start) FROM analytics.predictions)
""")
c1, c2, c3, c4 = st.columns(4)
c1.metric("Latest ingested block (UTC)", f"{status['latest_block']:%Y-%m-%d %H:%M}")
c2.metric("Probes scored", len(latest))
c3.metric("Predicted degraded in next block", int(latest["predicted_degraded"].sum()))
c4.metric("Degraded now", int(latest["current_degraded"].sum()))

st.subheader("Probes most at risk in the next block")
st.dataframe(
    latest.sort_values("probability", ascending=False).head(20)
          .rename(columns={"prb_id": "probe", "current_degraded": "degraded now"}),
    hide_index=True, use_container_width=True,
)

# --- History ----------------------------------------------------------------------------------------------------------
hist = query("""
    SELECT date_trunc('hour', target_block_start) AS hour,
           avg(probability)                        AS mean_predicted_probability,
           avg(actual_degraded)                    AS actual_degraded_share
    FROM analytics.prediction_outcomes
    GROUP BY 1 ORDER BY 1
""").set_index("hour")
st.subheader("Predicted risk vs. actual degradation (hourly)")
st.line_chart(hist)

# --- Model quality on resolved predictions ----------------------------------------------------------------------------
resolved = query("""
    SELECT predicted_degraded, current_degraded, actual_degraded, model_version
    FROM analytics.prediction_outcomes
    WHERE actual_degraded IS NOT NULL
""")
st.subheader(f"Quality on {len(resolved)} resolved predictions")
if resolved.empty:
    st.info("Outcomes appear 15 minutes after a prediction.")
else:
    quality = pd.DataFrame({
        "model": scores(resolved["actual_degraded"], resolved["predicted_degraded"]),
        "persistence baseline": scores(resolved["actual_degraded"], resolved["current_degraded"]),
    }).T
    st.dataframe(quality.style.format("{:.3f}"), use_container_width=True)

st.caption(f"Model version(s): {', '.join(sorted(resolved['model_version'].str[:8].unique())) or '-'} "
           "(md5 of models/model.pkl, see dvc.lock). Data refreshes every 15 minutes.")
