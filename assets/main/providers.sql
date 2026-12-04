-- asset.description = PDP service providers.

-- asset.column = provider_id | Service provider registry identifier.

-- asset.not_null = provider_id
-- asset.unique = provider_id

select * exclude (provider_type, registry_address, market_version, organization)
from model.foc_providers
where provider_type = 'pdp'
order by provider_id
