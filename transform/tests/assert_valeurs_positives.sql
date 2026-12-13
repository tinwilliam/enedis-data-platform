-- Constat 14 : consommations et nombres de sites strictement positifs.
select * from {{ ref('fct_consommation') }}
where nb_sites <= 0 or conso_totale_mwh <= 0
