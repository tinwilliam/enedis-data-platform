-- Utilise le nom de schéma tel quel (staging, marts) au lieu de le préfixer par celui du profil.
{% macro generate_schema_name(custom_schema_name, node) -%}
    {{ custom_schema_name | trim if custom_schema_name else target.schema }}
{%- endmacro %}
