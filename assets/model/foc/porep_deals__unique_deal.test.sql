select market_address, deal_id, count(*) as n
from model.foc_porep_deals
group by 1, 2
having count(*) > 1
