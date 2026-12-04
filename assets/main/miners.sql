-- asset.description = Miner power and lifetime activity.

-- asset.not_null = miner_id
-- asset.not_null = has_power
-- asset.not_null = has_sector_activity
-- asset.not_null = has_market_deals
-- asset.unique = miner_id

select *
from model.network_miners
order by quality_adjusted_power_tibs desc nulls last, miner_id
