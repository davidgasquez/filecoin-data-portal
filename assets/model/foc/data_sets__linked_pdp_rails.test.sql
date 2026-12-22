select d.data_set_id, d.pdp_rail_id
from model.foc_data_sets as d
left join model.pay_rails as r on r.rail_id = d.pdp_rail_id
where (r.operator, r.data_set_id, r.service_role, r.payer, r.payee)
    is distinct from (d.service_address, d.data_set_id, 'pdp', d.owner, d.payee)
