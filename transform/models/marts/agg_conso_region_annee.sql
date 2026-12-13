-- Agrégat gold, prêt pour un tableau de bord : consommation par région et par année.
-- La moyenne par site est recalculée à partir des totaux, jamais sommée.
select
    f.annee,
    f.code_region,
    r.nom_region,
    sum(f.nb_sites)                                                    as nb_sites,
    sum(f.conso_totale_mwh)                                            as conso_totale_mwh,
    round((sum(f.conso_totale_mwh) / nullif(sum(f.nb_sites), 0))::numeric, 3)
                                                                       as conso_moyenne_par_site_mwh
from {{ ref('fct_consommation') }} f
join {{ ref('dim_region') }} r using (code_region)
group by f.annee, f.code_region, r.nom_region
