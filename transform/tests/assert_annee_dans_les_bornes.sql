-- Constat 1 : années entre 2011 et l'année courante.
select * from {{ ref('stg_enedis__consommation_region') }}
where annee < 2011 or annee > extract(year from current_date)
