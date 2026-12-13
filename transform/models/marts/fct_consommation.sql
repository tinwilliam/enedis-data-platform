-- Grain : année × région × catégorie × grand secteur × code NAF (constat 7).
select
    annee,
    code_region,
    categorie,
    grand_secteur,
    code_naf,
    nb_sites,
    conso_totale_mwh,
    conso_moyenne_mwh,
    nb_mailles_secretisees,
    version_source
from {{ ref('stg_enedis__consommation_region') }}
