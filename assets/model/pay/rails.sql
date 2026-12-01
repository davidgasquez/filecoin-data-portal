-- asset.description = Filecoin Pay rails reconstructed from onchain events.

-- asset.depends = raw.riba_eth_logs_decoded
-- asset.depends = raw.filecoin_api_rails
-- asset.depends = model.foc_porep_deals

-- asset.column = rail_id | Filecoin Pay rail identifier.
-- asset.column = payer | Payer address.
-- asset.column = payee | Payee address.
-- asset.column = token | ERC20 token address.
-- asset.column = token_symbol | ERC20 token symbol.
-- asset.column = token_decimals | ERC20 token decimals.
-- asset.column = is_stablecoin | Whether the rail token is a tagged stablecoin.
-- asset.column = operator | Operator address.
-- asset.column = service | Service classification.
-- asset.column = service_role | FWSS rail role (pdp, cdn, cache_miss) from data set creation, if any.
-- asset.column = porep_market_version | PoRep Market release line (v1 or v2) for FCSS rails, if any.
-- asset.column = validator | Validator address.
-- asset.column = service_fee_recipient | Service fee recipient address.
-- asset.column = commission_rate_bps | Commission rate in basis points.
-- asset.column = is_arr_eligible | Whether the rail counts toward recurring run-rate (tagged stablecoin, non-Dealbot payer).
-- asset.column = created_block | Creation block number.
-- asset.column = created_log_index | Creation log index.
-- asset.column = created_transaction_hash | Creation transaction hash.
-- asset.column = created_at | UTC creation timestamp.
-- asset.column = terminated_block | Termination block number, if any.
-- asset.column = terminated_log_index | Termination log index, if any.
-- asset.column = terminated_transaction_hash | Termination transaction hash, if any.
-- asset.column = terminated_by | Address that terminated the rail, if any.
-- asset.column = terminated_end_epoch | End epoch emitted on termination, if any.
-- asset.column = terminated_at | UTC termination timestamp, if any.
-- asset.column = terminated_end_at | UTC termination end timestamp, if any.
-- asset.column = is_terminated | Whether the rail has a termination event.
-- asset.column = data_set_id | Warm Storage data set paid by the rail, if any.
-- asset.column = state | Current lifecycle state (active, terminated, finalized), from the Filecoin API.
-- asset.column = payment_rate | Current payment rate in token base units per epoch, from the Filecoin API.
-- asset.column = lockup_period | Current lockup period in epochs, from the Filecoin API.
-- asset.column = lockup_fixed | Current fixed lockup in token base units, from the Filecoin API.
-- asset.column = settled_up_to | Epoch settled up to, from the Filecoin API.
-- asset.column = total_settled_amount | Cumulative settled amount in token base units, from the Filecoin API.
-- asset.column = total_net_payee_amount | Cumulative settled amount net to payee in token base units, from the Filecoin API.
-- asset.column = total_one_time_amount | Cumulative one-time payments in token base units, from the Filecoin API.
-- asset.column = total_one_time_net_payee_amount | Cumulative one-time payments net to payee in token base units, from the Filecoin API.
-- asset.column = api_indexed_block | Latest API indexer block before the snapshot.
-- asset.column = api_observed_at | UTC Filecoin API snapshot timestamp.

-- asset.not_null = rail_id
-- asset.unique = rail_id

with params as (
    select
        1598306400 as genesis_timestamp,
        '0x8408502033c418e1bbc97ce9ac48e5528f371a9f' as fwss_operator,
        '0x56e53c5e7f27504b810494cc3b88b2aa0645a839' as storacha_operator,
        '0x9d4f07b948e87941a4bf4ab335d7a7d854843d75' as fil_one_operator
),
tokens as (
    select
        '0x80b98d3aa09ffff255c3ba4a241111ff1262f045' as token,
        'USDFC' as token_symbol,
        18 as token_decimals,
        true as is_stablecoin
    union all
    select
        '0xeb466342c4d449bc9f53a865d5cb90586f405215' as token,
        'USDC.axl' as token_symbol,
        6 as token_decimals,
        true as is_stablecoin
),
-- Dealbot wallets: any payer whose data set creation metadata carries a dealbotDS slot or source=dealbot.
-- Wallet-level, all-time, since Dealbot wallets predate both tags (untagged and source=filecoin-pin sets).
dealbot_payers as (
    select distinct lower(json_extract_string(args, '$.payer')) as payer
    from raw.riba_eth_logs_decoded
    where contract_name = 'filecoin_warm_storage_service'
      and event_name = 'DataSetCreated'
      and (
          list_contains(json_extract_string(args, '$.metadataKeys[*]'), 'dealbotDS')
          or json_extract_string(args, '$.metadataValues[*]')[
              list_position(json_extract_string(args, '$.metadataKeys[*]'), 'source')
          ] = 'dealbot'
      )
),
rail_created as (
    select
        cast(json_extract_string(args, '$.railId') as bigint) as rail_id,
        lower(json_extract_string(args, '$.payer')) as payer,
        lower(json_extract_string(args, '$.payee')) as payee,
        lower(json_extract_string(args, '$.token')) as token,
        lower(json_extract_string(args, '$.operator')) as operator,
        lower(json_extract_string(args, '$.validator')) as validator,
        lower(json_extract_string(args, '$.serviceFeeRecipient')) as service_fee_recipient,
        cast(json_extract_string(args, '$.commissionRateBps') as bigint) as commission_rate_bps,
        block_number as created_block,
        log_index as created_log_index,
        transaction_hash as created_transaction_hash,
        to_timestamp(block_number * 30 + (select genesis_timestamp from params)) as created_at,
        row_number() over (
            partition by cast(json_extract_string(args, '$.railId') as bigint)
            order by block_number, log_index
        ) as row_num
    from raw.riba_eth_logs_decoded
    where contract_name = 'filecoin_pay_v1'
      and event_name = 'RailCreated'
),
rail_terminated as (
    select
        cast(json_extract_string(args, '$.railId') as bigint) as rail_id,
        block_number as terminated_block,
        log_index as terminated_log_index,
        transaction_hash as terminated_transaction_hash,
        lower(json_extract_string(args, '$.by')) as terminated_by,
        cast(json_extract_string(args, '$.endEpoch') as bigint) as terminated_end_epoch,
        to_timestamp(block_number * 30 + (select genesis_timestamp from params)) as terminated_at,
        to_timestamp(cast(json_extract_string(args, '$.endEpoch') as bigint) * 30 + (select genesis_timestamp from params)) as terminated_end_at,
        row_number() over (
            partition by cast(json_extract_string(args, '$.railId') as bigint)
            order by block_number, log_index
        ) as row_num
    from raw.riba_eth_logs_decoded
    where contract_name = 'filecoin_pay_v1'
      and event_name = 'RailTerminated'
),
fwss_rail_roles as (
    select distinct rail_id, role
    from (
        select
            unnest([
                cast(json_extract_string(args, '$.pdpRailId') as bigint),
                nullif(cast(json_extract_string(args, '$.cdnRailId') as bigint), 0),
                nullif(cast(json_extract_string(args, '$.cacheMissRailId') as bigint), 0)
            ]) as rail_id,
            unnest(['pdp', 'cdn', 'cache_miss']) as role
        from raw.riba_eth_logs_decoded
        where contract_name = 'filecoin_warm_storage_service'
          and event_name = 'DataSetCreated'
    )
    where rail_id is not null
),
porep_rails as (
    select rail_id, min(market_version) as market_version
    from model.foc_porep_deals
    where rail_id is not null
    group by 1
)
select
    created.rail_id,
    created.payer,
    created.payee,
    created.token,
    tokens.token_symbol,
    tokens.token_decimals,
    coalesce(tokens.is_stablecoin, false) as is_stablecoin,
    created.operator,
    case
        when porep.rail_id is not null then 'FCSS'
        when created.operator = (select storacha_operator from params) then 'Storacha'
        when created.operator = (select fil_one_operator from params) then 'FIL One Storage'
        when created.operator = (select fwss_operator from params) then 'FWSS'
        else 'Other'
    end as service,
    if(created.operator = (select fwss_operator from params), roles.role, null) as service_role,
    porep.market_version as porep_market_version,
    created.validator,
    created.service_fee_recipient,
    created.commission_rate_bps,
    coalesce(tokens.is_stablecoin, false)
        and created.payer not in (select payer from dealbot_payers) as is_arr_eligible,
    created.created_block,
    created.created_log_index,
    created.created_transaction_hash,
    created.created_at,
    terminated.terminated_block,
    terminated.terminated_log_index,
    terminated.terminated_transaction_hash,
    terminated.terminated_by,
    terminated.terminated_end_epoch,
    terminated.terminated_at,
    terminated.terminated_end_at,
    terminated.terminated_block is not null as is_terminated,
    api.data_set_id,
    api.state,
    api.payment_rate,
    api.lockup_period,
    api.lockup_fixed,
    api.settled_up_to,
    api.total_settled_amount,
    api.total_net_payee_amount,
    api.total_one_time_amount,
    api.total_one_time_net_payee_amount,
    api.indexed_block as api_indexed_block,
    api.observed_at as api_observed_at
from rail_created as created
left join tokens
    on created.token = tokens.token
left join rail_terminated as terminated
    on created.rail_id = terminated.rail_id
   and terminated.row_num = 1
left join raw.filecoin_api_rails as api
    on created.rail_id = api.rail_id
left join fwss_rail_roles as roles
    on created.rail_id = roles.rail_id
left join porep_rails as porep
    on created.rail_id = porep.rail_id
where created.row_num = 1
order by created_at desc
