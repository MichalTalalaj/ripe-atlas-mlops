'''
Validate if data is appropriate for further analysis
'''
from pyspark.sql import SparkSession, Column, Window
from pyspark.sql import functions as F
from datetime import datetime
import json
import sys
from pathlib import Path
import pyarrow.parquet as pq

PK_cols = ["prb_id" ,"block_start"]
needed_cols = ["n_pings", "loss_pct" , "is_degraded"]
target = "next_block_degraded"


def check_data(path: str, mode: str = "train"):

    spark = (
        SparkSession.Builder()
            .master("local[2]")
            .appName("validate")
            .getOrCreate()
    )

    spark.sparkContext.setLogLevel("ERROR")


    fixed_path = "/tmp/input_us.parquet"
    pq.write_table(pq.read_table(path), fixed_path, coerce_timestamps="us", allow_truncated_timestamps=True)
    df = spark.read.parquet(fixed_path)

    warnings, errors = [], []

    try:

        #Basic check - is there any data, do we have needed columns?
        rows = df.count() #How many rows are there
        cols = dict(df.dtypes) #What are the columns 

        required_columns = needed_cols + [target if mode=="train" else []] #What columns have to be present - if training we need labels

        if rows == 0:
            errors.append("Dataset is empty!")


        missing_cols = set(required_columns) - set(cols)

        if missing_cols:
            errors.append(f"Not all required columns are included! Missing: {missing_cols}")

        if not errors:

            #Check if PK columns are not null:
            nulls = df.filter(F.col("prb_id").isNull() | F.col("block_start").isNull()).count()

            if nulls:
                errors.append("NULLs in PK!")

            #Check if PK are unique:
            dups = rows - df.select(*PK_cols).distinct().count()

            if dups:
                errors.append("PK should be unique!")

        if errors:
            print(f"ERRORS! {errors}")
        else:
            print("PASSED!")
    
    finally:
        df.unpersist()
        spark.stop()




if __name__ == "__main__":
    #python "$PWD/src/get_data.py" "$PWD/data/processed/block_features.parquet"
    check_data(sys.argv[1], sys.argv[2] if len(sys.argv)> 2 else "train")



