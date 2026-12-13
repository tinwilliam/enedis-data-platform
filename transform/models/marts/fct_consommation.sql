-- Table de faits. Grain : année × région × catégorie × secteur (constat 7).
-- Mesures additives : nb_sites, conso_totale_mwh.
-- conso_moyenne_mwh n'est PAS additive : ne jamais la sommer, la recalculer (total / sites).
select
    {{ dbt_utils.generate_surrogate_key(['grand_secteur', 'code_naf']) }}  as secteur_id,
    annee,
    code_region,
    categorie                                                              as code_categorie,
    nb_sites,
    conso_totale_mwh,
    conso_moyenne_mwh,
    nb_mailles_secretisees,
    version_source
from {{ ref('stg_enedis__consommation_region') }}
