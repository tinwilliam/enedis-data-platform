-- Dimension temps, au grain de l'année (le jeu Enedis est annuel).
-- Constat 12 : avant 2018, les petits professionnels ne sont pas ventilés par secteur.
select distinct
    annee,
    annee < {{ var('annee_rupture') }}      as est_avant_ventilation_secteurs
from {{ ref('stg_enedis__consommation_region') }}
