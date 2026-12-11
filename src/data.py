"""Load the block-level dataset and split it by time (train -> valid -> test)."""
import pandas as pd

TARGET = "next_block_degraded"


def load_dataset(cfg: dict) -> pd.DataFrame:
    """Read the exported features, keep labelled blocks with enough probe history, sort by time."""
    df = pd.read_parquet(cfg["path"])
    df = df[df[TARGET].notna() & (df["n_past_blocks"] >= cfg["min_past_blocks"])].copy()
    df[TARGET] = df[TARGET].astype(int)
    return df.sort_values(["block_start", "prb_id"]).reset_index(drop=True)


def time_split(df: pd.DataFrame, cfg: dict):
    """Chronological split on block_start, so every probe is cut at the same moment.

    train: oldest blocks, fits the model
    valid: next blocks, used only to choose the decision threshold
    test : most recent blocks, used only for the final metrics
    """
    blocks = df["block_start"].drop_duplicates().sort_values().reset_index(drop=True)
    n = len(blocks)
    if n < 10:
        raise ValueError(f"Only {n} time blocks after filtering - collect more data first.")
    test_start = blocks.iloc[int(n * (1 - cfg["test_fraction"]))]
    valid_start = blocks.iloc[int(n * (1 - cfg["test_fraction"] - cfg["valid_fraction"]))]

    train = df[df["block_start"] < valid_start]
    valid = df[(df["block_start"] >= valid_start) & (df["block_start"] < test_start)]
    test = df[df["block_start"] >= test_start]
    return train, valid, test
