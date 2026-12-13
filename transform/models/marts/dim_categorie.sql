-- Les libellés ne sont pas dans les données Enedis : ils viennent du seed categories_consommation.
select
    code_categorie,
    libelle_categorie
from {{ ref('categories_consommation') }}
