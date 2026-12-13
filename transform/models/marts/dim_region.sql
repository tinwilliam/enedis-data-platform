select distinct
    code_region,
    nom_region
from {{ ref('stg_enedis__consommation_region') }}
