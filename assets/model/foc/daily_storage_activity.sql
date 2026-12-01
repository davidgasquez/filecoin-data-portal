-- asset.description = Daily warm storage billing and inventory, and cold storage PoRep Market V2 activity.

-- asset.depends = model.network_daily_fevm_checkpoints
-- asset.depends = model.pay_rail_rate_intervals
-- asset.depends = model.foc_data_sets
-- asset.depends = model.foc_daily_data_set_storage
-- asset.depends = raw.riba_eth_logs
-- asset.depends = raw.riba_eth_logs_decoded
-- asset.depends = model.foc_providers
-- asset.depends = model.foc_porep_deals
-- asset.depends = model.pay_payments

-- asset.column = date | UTC date.
-- asset.column = warm_storage_billing_payers | Payers with at least one data set billing at a positive PDP rail rate at end of day.
-- asset.column = warm_storage_billing_data_sets | Data sets billing at a positive PDP rail rate at end of day.
-- asset.column = warm_storage_new_billing_payers | Payers whose first data set started billing on the date.
-- asset.column = warm_storage_new_billing_data_sets | Data sets whose billing started on the date.
-- asset.column = warm_storage_stored_pieces | Pieces stored in data sets at end of day.
-- asset.column = warm_storage_stored_bytes | Raw payload bytes of pieces stored in data sets at end of day, counting every stored copy.
-- asset.column = cold_storage_new_providers | Providers registered on the V2 SPRegistry on the date.
-- asset.column = cold_storage_total_providers | Providers registered on the V2 SPRegistry up to the date.
-- asset.column = cold_storage_active_providers | Providers with a V2 deal payment-activated by the date and not finalized or terminated before it.
-- asset.column = cold_storage_active_deals | V2 deals payment-activated by the date and not finalized or terminated before it.
-- asset.column = cold_storage_settlements | USDFC RailSettled events on rails linked to V2 deals.
-- asset.column = cold_storage_net_settled_usdfc | Net USDFC settled to payees on rails linked to V2 deals.
-- asset.column = cold_storage_cumulative_net_settled_usdfc | Cumulative net USDFC settled to payees on rails linked to V2 deals.

-- asset.not_null = date
-- asset.unique = date

with billing_intervals as (
    select
        data_sets.data_set_id,
        data_sets.owner as payer,
        intervals.start_ordinal,
        intervals.end_ordinal
    from model.foc_data_sets as data_sets
    join model.pay_rail_rate_intervals as intervals
        on data_sets.pdp_rail_id = intervals.rail_id
    where intervals.rate_wei_per_epoch > 0
),
data_set_first_billing as (
    select
        data_set_id,
        payer,
        min(start_ordinal) as first_billing_ordinal
    from billing_intervals
    group by 1, 2
),
data_set_first_billing_dates as (
    select
        first_billing.data_set_id,
        first_billing.payer,
        min(checkpoints.date) as first_billing_date
    from data_set_first_billing as first_billing
    join model.network_daily_fevm_checkpoints as checkpoints
        on first_billing.first_billing_ordinal <= checkpoints.checkpoint_ordinal
    group by 1, 2
),
warm_days as (
    select date, checkpoint_ordinal
    from model.network_daily_fevm_checkpoints
    where date >= (select min(first_billing_date) from data_set_first_billing_dates)
),
payer_first_billing_dates as (
    select
        payer,
        min(first_billing_date) as first_billing_date
    from data_set_first_billing_dates
    group by 1
),
new_billing_payers as (
    select
        first_billing_date as date,
        count(*) as new_billing_payers
    from payer_first_billing_dates
    group by 1
),
new_billing_data_sets as (
    select
        first_billing_date as date,
        count(*) as new_billing_data_sets
    from data_set_first_billing_dates
    group by 1
),
billing_counts as (
    select
        warm_days.date,
        count(distinct intervals.payer) as billing_payers,
        count(distinct intervals.data_set_id) as billing_data_sets
    from warm_days
    left join billing_intervals as intervals
        on intervals.start_ordinal <= warm_days.checkpoint_ordinal
       and coalesce(intervals.end_ordinal, 9223372036854775807) > warm_days.checkpoint_ordinal
    group by 1
),
warm_storage as (
    select
        billing_counts.date,
        billing_counts.billing_payers as warm_storage_billing_payers,
        billing_counts.billing_data_sets as warm_storage_billing_data_sets,
        coalesce(new_billing_payers.new_billing_payers, 0) as warm_storage_new_billing_payers,
        coalesce(new_billing_data_sets.new_billing_data_sets, 0) as warm_storage_new_billing_data_sets
    from billing_counts
    left join new_billing_payers
        using (date)
    left join new_billing_data_sets
        using (date)
),
data_set_inventory_changes as (
    select
        date,
        stored_pieces - coalesce(lag(stored_pieces) over w, 0) as pieces,
        stored_bytes - coalesce(lag(stored_bytes) over w, 0) as bytes
    from model.foc_daily_data_set_storage
    window w as (partition by data_set_id order by date)
),
inventory_changes as (
    select date, sum(pieces) as pieces, sum(bytes) as bytes
    from data_set_inventory_changes
    group by 1
),
inventory as (
    select
        checkpoints.date,
        cast(sum(coalesce(changes.pieces, 0)) over (order by checkpoints.date) as bigint) as warm_storage_stored_pieces,
        cast(sum(coalesce(changes.bytes, 0)) over (order by checkpoints.date) as bigint) as warm_storage_stored_bytes
    from model.network_daily_fevm_checkpoints as checkpoints
    left join inventory_changes as changes
        using (date)
    where checkpoints.date >= (select min(date) from inventory_changes)
),
cold_days as (
    select file_date as date
    from (select distinct file_date, source_etag from raw.riba_eth_logs) as raw_dates
    left join (select distinct file_date, source_etag, true as is_decoded from raw.riba_eth_logs_decoded)
        using (file_date, source_etag)
    where file_date >= (
        select min(file_date)
        from raw.riba_eth_logs_decoded
        where contract_name in ('porep_market_v2', 'porep_sp_registry_v2')
    ) and file_date < timezone('UTC', now())::date
    qualify bool_and(is_decoded is not null) over (order by file_date)
        and count(*) over (order by file_date) = file_date - min(file_date) over () + 1
),
registrations as (
    select cast(timezone('UTC', registered_at) as date) as date, count(*) as new_providers
    from model.foc_providers
    where provider_type = 'porep'
      and market_version = 'v2'
    group by 1
),
active as (
    select cold_days.date, count(distinct deals.provider_id) as active_providers, count(*) as active_deals
    from cold_days
    join model.foc_porep_deals as deals
        on deals.payment_activated_date <= cold_days.date
       and (deals.ended_date is null or deals.ended_date >= cold_days.date)
    where deals.market_version = 'v2'
    group by 1
),
settlements as (
    select date, count(*) as settlements, sum(net_payee_amount) as net_settled_usdfc
    from model.pay_payments
    where event_name = 'RailSettled'
      and token_symbol = 'USDFC'
      and rail_id in (select rail_id from model.foc_porep_deals where market_version = 'v2')
    group by 1
),
cold_storage as (
    select
        date,
        coalesce(new_providers, 0) as cold_storage_new_providers,
        cast(sum(coalesce(new_providers, 0)) over (order by date) as bigint) as cold_storage_total_providers,
        coalesce(active_providers, 0) as cold_storage_active_providers,
        coalesce(active_deals, 0) as cold_storage_active_deals,
        coalesce(settlements, 0) as cold_storage_settlements,
        coalesce(net_settled_usdfc, 0) as cold_storage_net_settled_usdfc,
        sum(coalesce(net_settled_usdfc, 0)) over (order by date) as cold_storage_cumulative_net_settled_usdfc
    from cold_days
    left join registrations using (date)
    left join active using (date)
    left join settlements using (date)
)
select *
from warm_storage
full join inventory
    using (date)
full join cold_storage
    using (date)
order by date desc
