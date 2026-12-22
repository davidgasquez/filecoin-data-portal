select rails.rail_id
from model.pay_rails as rails
join raw.filecoin_api_rails as api using (rail_id)
where api.data_set_id is not null
  and rails.data_set_id is distinct from api.data_set_id
