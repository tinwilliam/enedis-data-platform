import logging
import os
import sys
from datetime import datetime, timezone
from pathlib import Path

import pandas as pd
import requests

logging.basicConfig(level=os.getenv("LOG_LEVEL", "INFO"))
log = logging.getLogger("ingest")

BASE_URL = os.getenv("ENEDIS_BASE_URL", "https://opendata.enedis.fr/data-fair/api/v1/datasets")
DATASET_ID = os.environ["DATASET_ID"]          # obligatoire : échoue tôt si absent
OUTPUT_DIR = Path(os.getenv("OUTPUT_DIR", "/data/bronze"))
PAGE_SIZE = int(os.getenv("PAGE_SIZE", "1000"))
TIMEOUT = 60


def get_metadata(session: requests.Session, dataset_id: str) -> dict:
    """Fiche du jeu de données : jamais mise en cache, donne la version publiée."""
    resp = session.get(f"{BASE_URL}/{dataset_id}", timeout=TIMEOUT)
    resp.raise_for_status()
    return resp.json()


def fetch_lines(session: requests.Session, dataset_id: str, version: str) -> tuple[pd.DataFrame, int]:
    """Lit toutes les lignes en suivant la pagination `next`."""
    url = f"{BASE_URL}/{dataset_id}/lines"
    params = {"size": PAGE_SIZE, "finalizedAt": version}
    rows, total = [], None
    while url:
        resp = session.get(url, params=params, timeout=TIMEOUT)
        resp.raise_for_status()
        body = resp.json()
        total = body.get("total", total)
        rows.extend(body["results"])
        url, params = body.get("next"), None   # `next` contient déjà tous les paramètres
        log.info("%s / %s lignes récupérées", len(rows), total)
    return pd.DataFrame(rows), total


def add_metadata(df: pd.DataFrame, dataset_id: str, version: str) -> pd.DataFrame:
    df = df.copy()
    df["_source"] = dataset_id
    df["_version"] = version
    df["_ingested_at"] = datetime.now(timezone.utc)
    return df


def main() -> None:
    with requests.Session() as session:
        version = get_metadata(session, DATASET_ID)["finalizedAt"]
        target = OUTPUT_DIR / DATASET_ID / f"version={version.replace(':', '-')}" / "data.parquet"

        # Détection de changement : une version déjà ingérée n'est pas retéléchargée
        if target.exists():
            log.info("Version %s déjà ingérée : rien à faire", version)
            return

        df, total = fetch_lines(session, DATASET_ID, version)
        if total is not None and len(df) != total:
            log.error("Lignes annoncées : %s, reçues : %s", total, len(df))
            sys.exit(1)
# une ligne de commentaire
    df = add_metadata(df, DATASET_ID, version)
    target.parent.mkdir(parents=True, exist_ok=True)
    tmp = target.with_name("data.parquet.tmp")
    df.to_parquet(tmp, index=False)
    tmp.rename(target)   # écriture atomique : jamais de fichier à moitié écrit
    log.info("%s lignes écrites dans %s", len(df), target)
# une ligne de commentaire
# une ligne de commentaire
# une ligne de commentaire
# une ligne de commentaire
# une ligne de commentaire
if __name__ == "__main__":
    main()