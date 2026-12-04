-- asset.description = Filecoin Pay rails.

-- asset.column = rate_history | Sparse end-of-day rates in token base units per epoch, ordered by date.
-- asset.column = history_start | First UTC date in FEVM checkpoint coverage.
-- asset.column = history_end | Last UTC date in FEVM checkpoint coverage.

select
    rail_id,
    payer,
    payee,
    token,
    token_symbol,
    token_decimals,
    is_stablecoin,
    operator,
    service,
    service_role,
    porep_market_version,
    validator,
    service_fee_recipient,
    commission_rate_bps,
    is_arr_eligible,
    created_block,
    created_log_index,
    created_transaction_hash,
    created_at,
    terminated_block,
    terminated_log_index,
    terminated_transaction_hash,
    terminated_by,
    terminated_end_epoch,
    terminated_at,
    terminated_end_at,
    is_terminated,
    data_set_id,
    state,
    payment_rate,
    lockup_period,
    lockup_fixed,
    settled_up_to,
    total_settled_amount,
    total_net_payee_amount,
    total_one_time_amount,
    total_one_time_net_payee_amount,
    api_indexed_block,
    api_observed_at,
    history.rate_history,
    coverage.history_start,
    coverage.history_end
from model.pay_rails
left join (
    select rail_id, list(struct_pack(date := date, rate := rate_wei_per_epoch) order by date) as rate_history
    from model.pay_daily_rail_rates group by rail_id
) as history using (rail_id)
cross join (
    select min(date) as history_start, max(date) as history_end
    from model.network_daily_fevm_checkpoints where date < current_date
) as coverage
