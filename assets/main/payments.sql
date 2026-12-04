-- asset.description = Filecoin Pay payment events.

-- asset.not_null = date
-- asset.not_null = event_at
-- asset.not_null = block_number
-- asset.not_null = transaction_hash
-- asset.not_null = event_name
-- asset.not_null = rail_id
-- asset.not_null = payer
-- asset.not_null = payee
-- asset.not_null = operator
-- asset.not_null = token
-- asset.not_null = is_stablecoin

select
    date,
    event_at,
    block_number,
    transaction_hash,
    event_name,
    rail_id,
    payer,
    payee,
    operator,
    service,
    service_role,
    porep_market_version,
    service_fee_recipient,
    token,
    token_symbol,
    token_decimals,
    is_stablecoin,
    gross_amount,
    net_payee_amount,
    operator_commission,
    network_fee,
    gross_amount_usd
from model.pay_payments
order by event_at desc
