-- Constat 8 : conso_totale_mwh = nb_sites × conso_moyenne_mwh, à 1 % près.
select * from {{ ref('fct_consommation') }}
where abs(conso_totale_mwh - nb_sites * conso_moyenne_mwh) / nullif(conso_totale_mwh, 0) > 0.01
