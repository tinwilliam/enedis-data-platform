-- Version publiée la plus récente, typée et renommée.
-- Les colonnes techniques Data Fair (_id, _i, _rand, _score) ne sont pas reprises (constat 3).
-- Constat 18 : Postgres tronque les noms de colonnes à 63 caractères, sans erreur.
-- Deux colonnes sont concernées ; on les lit sous leur nom tronqué et on les renomme.

with source as (
    select * from {{ source('raw', 'consommation_region') }}
),

derniere_version as (
    select max(_version) as version from source
)

select
    cast(annee as integer)                              as annee,                    -- constat 1
    code_region,
    nom_region,
    code_categorie_consommation                         as categorie,
    code_grand_secteur                                  as grand_secteur,
    code_secteur_naf2                                   as code_naf,
    cast(nb_sites as integer)                           as nb_sites,
    conso_totale_mwh,
    conso_moyenne_mwh,
    cast(nombre_de_mailles_secretisees as integer)      as nb_mailles_secretisees,   -- constats 2 et 10 : nul = inconnu
    part_thermosensible,
    thermosensibilite_totale_kwh_dju,
    conso_totale_usages_thermosensibles_mwh,
    conso_totale_usages_non_thermosensibles_mwh,
    conso_totale_corrigee_de_l_alea_climatique_usages_thermosensibl
                                                        as conso_totale_thermosensible_corrigee_mwh,   -- constat 18
    conso_moyenne_corrigee_de_l_alea_climatique_usages_thermosensib
                                                        as conso_moyenne_thermosensible_corrigee_mwh,  -- constat 18
    dju_a_tr,
    dju_a_tn,
    _version                                            as version_source
from source
where _version = (select version from derniere_version)
