select provider_type, registry_address, provider_id, count(*) as n
from model.foc_providers
group by all
having count(*) > 1
