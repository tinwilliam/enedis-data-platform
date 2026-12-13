-- L'agrégat gold doit retomber exactement sur le total de la table de faits, année par année.
with faits as (
    select annee, sum(conso_totale_mwh) as total from {{ ref('fct_consommation') }} group by annee
),
agregat as (
    select annee, sum(conso_totale_mwh) as total from {{ ref('agg_conso_region_annee') }} group by annee
)
select *
from faits f
full join agregat a using (annee)
where abs(coalesce(f.total, 0) - coalesce(a.total, 0)) > 0.001
