-- Constat 5 : la thermosensibilité ne concerne que le résidentiel, et une partie des années.
select
    annee,
    code_region,
    part_thermosensible,
    thermosensibilite_totale_kwh_dju,
    conso_totale_usages_thermosensibles_mwh,
    conso_totale_usages_non_thermosensibles_mwh,
    conso_totale_thermosensible_corrigee_mwh,
    conso_moyenne_thermosensible_corrigee_mwh,
    dju_a_tr,
    dju_a_tn
from {{ ref('stg_enedis__consommation_region') }}
where categorie = 'RES'
  and part_thermosensible is not null
