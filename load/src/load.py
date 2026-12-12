"""Charge la dernière version du bronze (Parquet) dans Postgres, schéma raw.

Idempotent : une version déjà chargée n'est pas rechargée.
Atomique : la vérification et l'insertion se font dans une seule transaction.
"""
import logging
import os
import sys
from pathlib import Path

import pandas as pd
from sqlalchemy import create_engine, inspect, text

logging.basicConfig(level=os.getenv("LOG_LEVEL", "INFO"))
log = logging.getLogger("load")

BRONZE_DIR = Path(os.getenv("BRONZE_DIR", "/data/bronze"))
DATASET_ID = os.environ["DATASET_ID"]
DATABASE_URL = os.environ["DATABASE_URL"]      # postgresql+psycopg://user:motdepasse@postgres:5432/enedis
SCHEMA = os.getenv("RAW_SCHEMA", "raw")
TABLE = os.getenv("RAW_TABLE", "consommation_region")


def latest_partition(bronze_dir: Path, dataset_id: str) -> Path:
    """Fichier Parquet de la version la plus récente (noms de partition ISO, donc triables)."""
    partitions = sorted((bronze_dir / dataset_id).glob("version=*/data.parquet"))
    if not partitions:
        raise FileNotFoundError(f"Aucune partition sous {bronze_dir / dataset_id}")
    return partitions[-1]


def main() -> None:
    path = latest_partition(BRONZE_DIR, DATASET_ID)
    df = pd.read_parquet(path)
    version = df["_version"].iloc[0]
    log.info("Partition %s : %s lignes, version %s", path.parent.name, len(df), version)

    engine = create_engine(DATABASE_URL)
    with engine.begin() as conn:                   # une seule transaction : tout ou rien
        conn.execute(text(f'create schema if not exists "{SCHEMA}"'))
        if inspect(conn).has_table(TABLE, schema=SCHEMA):
            deja = conn.execute(
                text(f'select count(*) from "{SCHEMA}"."{TABLE}" where _version = :v'), {"v": version}
            ).scalar_one()
            if deja:
                log.info("Version %s déjà chargée (%s lignes) : rien à faire", version, deja)
                return
        df.to_sql(TABLE, conn, schema=SCHEMA, if_exists="append", index=False, chunksize=1000, method="multi")
        charge = conn.execute(
            text(f'select count(*) from "{SCHEMA}"."{TABLE}" where _version = :v'), {"v": version}
        ).scalar_one()
        if charge != len(df):
            raise RuntimeError(f"{charge} lignes chargées au lieu de {len(df)} : transaction annulée")
    log.info("%s lignes chargées dans %s.%s", len(df), SCHEMA, TABLE)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        log.exception("Échec du chargement")
        sys.exit(1)
