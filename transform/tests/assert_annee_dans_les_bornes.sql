-- Constat 1 : années entre 2011 et l'année courante.
select * from {{ ref('fct_consommation') }}
where annee < 2011 or annee > extract(year from current_date)
