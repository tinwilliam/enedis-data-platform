-- Constat 14 : consommations et nombres de sites strictement positifs.
select * from {{ ref('stg_enedis__consommation_region') }}
where nb_sites <= 0 or conso_totale_mwh <= 0
