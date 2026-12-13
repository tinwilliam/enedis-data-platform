-- Constat 12 : PETIT_PROFESSIONNEL n'existe qu'avant la ventilation par secteur (2018).
select * from {{ ref('fct_consommation') }}
where grand_secteur = 'PETIT_PROFESSIONNEL' and annee >= {{ var('annee_rupture') }}
