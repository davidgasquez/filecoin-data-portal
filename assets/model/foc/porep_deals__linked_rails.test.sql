select deals.market_address, deals.deal_id, deals.rail_id
from model.foc_porep_deals as deals
left join model.pay_rails as rails using (rail_id)
where deals.rail_id is not null
qualify count(*) over (partition by deals.rail_id) <> 1 or rails.rail_id is null
