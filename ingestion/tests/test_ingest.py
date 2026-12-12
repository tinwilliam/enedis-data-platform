import os

# Le script lit DATASET_ID dès son import : on lui donne une valeur de test
os.environ.setdefault("DATASET_ID", "test-dataset")

import pandas as pd
from ingest import add_metadata


def test_add_metadata_ajoute_les_colonnes_techniques():
    df = pd.DataFrame({"annee": ["2024"], "conso_totale_mwh": [1.5]})
    result = add_metadata(df, "mon-jeu", "2026-12-01T10:00:00Z")
    # pour tester test unitaire en echec remplace "mon-jeu" par "autre-chose"
    assert result["_source"].iloc[0] == "mon-jeu"
    assert result["_version"].iloc[0] == "2026-12-01T10:00:00Z"
    assert "_ingested_at" in result.columns
    assert len(result) == 1


def test_add_metadata_ne_modifie_pas_le_dataframe_d_origine():
    df = pd.DataFrame({"annee": ["2024"]})
    add_metadata(df, "mon-jeu", "v1")

    assert list(df.columns) == ["annee"]