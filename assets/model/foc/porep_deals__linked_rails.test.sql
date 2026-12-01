select deals.market_address, deals.deal_id, deals.rail_id
from model.foc_porep_deals as deals
anti join model.pay_rails using (rail_id)
where deals.rail_id is not null
