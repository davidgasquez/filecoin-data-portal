-- asset.description = Daily Filecoin Pay activity and payment run-rate snapshots.

-- asset.depends = model.network_daily_fevm_checkpoints
-- asset.depends = model.pay_rails
-- asset.depends = model.pay_payments
-- asset.depends = model.pay_rail_rate_intervals

-- asset.column = date | UTC date.
-- asset.column = active_payers | Payers with at least one active rail at end of day.
-- asset.column = active_rails | Active rails at end of day.
-- asset.column = active_operators | Operators with at least one unterminated rail at end of day.
-- asset.column = filecoin_pay_paid_usd | Gross stablecoin paid through Filecoin Pay rails on the date, assuming tagged stablecoins at $1.
-- asset.column = filecoin_pay_gross_payment_volume_run_rate_usd | End-of-day annualized gross stablecoin payment volume run-rate from active eligible recurring Filecoin Pay rails.
-- asset.column = filecoin_pay_gross_payment_volume_run_rate_usdfc_usd | End-of-day annualized gross USDFC payment volume run-rate from active eligible recurring Filecoin Pay rails.
-- asset.column = filecoin_pay_gross_payment_volume_run_rate_usdc_axl_usd | End-of-day annualized gross USDC.axl payment volume run-rate from active eligible recurring Filecoin Pay rails.
-- asset.column = filecoin_pay_network_fee_arr_usd | End-of-day annualized Filecoin Pay network fee revenue from active eligible recurring stablecoin rails.

-- asset.not_null = date
-- asset.unique = date
-- asset.assert = (active_rails is null) = (filecoin_pay_paid_usd is null)
-- asset.assert = (filecoin_pay_gross_payment_volume_run_rate_usd is null) = (filecoin_pay_network_fee_arr_usd is null)

with starts as (
    select
        coalesce(
            (select min(date(created_at)) from model.pay_rails),
            (select min(date) from model.network_daily_fevm_checkpoints)
        ) as activity_start,
        (select min(date(start_at)) from model.pay_rail_rate_intervals) as run_rate_start
), days as (
    select date, checkpoint_ordinal
    from model.network_daily_fevm_checkpoints, starts
    where date >= least(activity_start, coalesce(run_rate_start, activity_start))
), rails as (
    select
        rail_id,
        payer,
        operator,
        created_block * 1000000 + created_log_index as created_ordinal,
        case
            when terminated_block is null then null
            else terminated_block * 1000000 + terminated_log_index
        end as terminated_ordinal
    from model.pay_rails
), daily_payments as (
    select
        date,
        sum(gross_amount_usd) as filecoin_pay_paid_usd
    from model.pay_payments
    where is_stablecoin
      and date < cast(timezone('UTC', now()) as date)
    group by 1
), active_counts as (
    select
        days.date,
        count(distinct rails.payer) as active_payers,
        count(distinct rails.rail_id) as active_rails,
        count(distinct rails.operator) as active_operators
    from days
    left join rails
        on rails.created_ordinal <= days.checkpoint_ordinal
       and coalesce(rails.terminated_ordinal, 9223372036854775807) > days.checkpoint_ordinal
    group by 1
), daily_rates as (
    select
        days.date,
        coalesce(sum(intervals.rate_token_per_epoch), 0) as stablecoin_rate_per_epoch,
        coalesce(
            sum(case when intervals.token_symbol = 'USDFC' then intervals.rate_token_per_epoch else 0 end),
            0
        ) as usdfc_rate_per_epoch,
        coalesce(
            sum(case when intervals.token_symbol = 'USDC.axl' then intervals.rate_token_per_epoch else 0 end),
            0
        ) as usdc_axl_rate_per_epoch
    from days
    left join model.pay_rail_rate_intervals as intervals
        on intervals.is_arr_eligible
       and intervals.is_stablecoin
       and intervals.rate_wei_per_epoch > 0
       and intervals.start_ordinal <= days.checkpoint_ordinal
       and coalesce(intervals.end_ordinal, 9223372036854775807) > days.checkpoint_ordinal
    group by 1
)
select
    days.date,
    if(days.date >= starts.activity_start, active_counts.active_payers, null) as active_payers,
    if(days.date >= starts.activity_start, active_counts.active_rails, null) as active_rails,
    if(days.date >= starts.activity_start, active_counts.active_operators, null) as active_operators,
    if(days.date >= starts.activity_start, coalesce(daily_payments.filecoin_pay_paid_usd, 0), null) as filecoin_pay_paid_usd,
    if(days.date >= starts.run_rate_start, daily_rates.stablecoin_rate_per_epoch * 2880 * 365, null)
        as filecoin_pay_gross_payment_volume_run_rate_usd,
    if(days.date >= starts.run_rate_start, daily_rates.usdfc_rate_per_epoch * 2880 * 365, null)
        as filecoin_pay_gross_payment_volume_run_rate_usdfc_usd,
    if(days.date >= starts.run_rate_start, daily_rates.usdc_axl_rate_per_epoch * 2880 * 365, null)
        as filecoin_pay_gross_payment_volume_run_rate_usdc_axl_usd,
    if(days.date >= starts.run_rate_start, daily_rates.stablecoin_rate_per_epoch * 2880 * 365 * 0.005, null)
        as filecoin_pay_network_fee_arr_usd
from days
cross join starts
left join active_counts using (date)
left join daily_payments using (date)
left join daily_rates using (date)
order by date desc
