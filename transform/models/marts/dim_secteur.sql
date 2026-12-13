-- Un secteur = un grand secteur + un code NAF de niveau 2.
-- Clé de substitution : un seul identifiant pour une clé naturelle à deux colonnes,
-- dont le code NAF peut être nul (generate_surrogate_key gère les nuls).
select distinct
    {{ dbt_utils.generate_surrogate_key(['grand_secteur', 'code_naf']) }}  as secteur_id,
    grand_secteur,
    code_naf
from {{ ref('stg_enedis__consommation_region') }}
