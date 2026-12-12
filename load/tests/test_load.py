import os

os.environ.setdefault("DATASET_ID", "test-dataset")
os.environ.setdefault("DATABASE_URL", "postgresql+psycopg://inutilise@localhost/inutilise")

import pytest
from load import latest_partition


def test_latest_partition_choisit_la_version_la_plus_recente(tmp_path):
    for version in ["2025-10-01T08-00-00.000Z", "2026-10-13T12-26-40.858Z", "2026-01-15T09-00-00.000Z"]:
        dossier = tmp_path / "jeu" / f"version={version}"
        dossier.mkdir(parents=True)
        (dossier / "data.parquet").touch()

    assert latest_partition(tmp_path, "jeu").parent.name == "version=2026-10-13T12-26-40.858Z"


def test_latest_partition_echoue_si_bronze_vide(tmp_path):
    with pytest.raises(FileNotFoundError):
        latest_partition(tmp_path, "jeu")
