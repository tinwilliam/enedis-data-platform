-- Constat 11 : toutes les régions présentes chaque année.
select annee, count(distinct code_region) as nb_regions
from {{ ref('fct_consommation') }}
group by annee
having count(distinct code_region) <> {{ var('nb_regions') }}
