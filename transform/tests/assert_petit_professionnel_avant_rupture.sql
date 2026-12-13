-- Constat 12 : PETIT_PROFESSIONNEL n'existe qu'avant la ventilation par secteur (2018).
select * from {{ ref('stg_enedis__consommation_region') }}
where grand_secteur = 'PETIT_PROFESSIONNEL' and annee >= {{ var('annee_rupture') }}
