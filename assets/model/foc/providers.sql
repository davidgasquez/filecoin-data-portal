-- asset.description = PDP service providers and PoRep Market storage provider registrations.

-- asset.depends = raw.riba_eth_logs_decoded
-- asset.depends = raw.rpc_providers

-- asset.column = provider_type | Provider registry type (pdp or porep).
-- asset.column = registry_address | Registry contract address that namespaces provider_id.
-- asset.column = provider_id | PDP registry identifier or PoRep storage provider actor ID.
-- asset.column = name | Provider name declared in the registry.
-- asset.column = description | Provider description declared in the registry.
-- asset.column = provider_address | Provider control address.
-- asset.column = payee | Payee address.
-- asset.column = is_registered | Whether the provider has a registration event.
-- asset.column = is_removed | Whether the provider has a removal event.
-- asset.column = removed_block | Removal block number, if any.
-- asset.column = removed_transaction_hash | Removal transaction hash, if any.
-- asset.column = removed_at | UTC removal timestamp, if any.
-- asset.column = is_provider_active | Whether the registry marks the provider active at the snapshot block.
-- asset.column = is_endorsed | Whether the provider is in the endorsement set at the snapshot block.
-- asset.column = product_type | Latest PDP product type label.
-- asset.column = offers_pdp_storage | Whether the provider is not removed and its latest PDP product event is not a removal.
-- asset.column = service_url | Service endpoint URL decoded from capabilities.
-- asset.column = location | Provider location decoded from capabilities.
-- asset.column = location_country_code | Country code parsed from the location DN.
-- asset.column = location_region | State or region parsed from the location DN.
-- asset.column = location_city | City parsed from the location DN.
-- asset.column = payment_token_address | Payment token address from capabilities.
-- asset.column = min_piece_size_bytes | Minimum supported piece size, in bytes.
-- asset.column = max_piece_size_bytes | Maximum supported piece size, in bytes.
-- asset.column = storage_price_per_tib_per_day | Storage price per TiB per day in token base units.
-- asset.column = min_proving_period_epochs | Minimum proving period, in epochs.
-- asset.column = supports_ipni_piece | Whether IPNI piece support is declared.
-- asset.column = supports_ipni_ipfs | Whether IPNI IPFS support is declared.
-- asset.column = ipni_peer_id_hex | Raw hex-encoded IPNI peer id.
-- asset.column = capacity_tib_text | Capacity text from extra capabilities, if any.
-- asset.column = capacity_tib | Parsed numeric capacity, in TiB, if any.
-- asset.column = service_status | Service status from extra capabilities, if any.
-- asset.column = capabilities_json | Latest active PDP capability key-value pairs.
-- asset.column = registered_block | Registration block number.
-- asset.column = registered_transaction_hash | Registration transaction hash.
-- asset.column = registered_at | UTC registration timestamp.
-- asset.column = product_updated_block | Latest PDP product lifecycle block.
-- asset.column = product_updated_transaction_hash | Latest PDP product lifecycle transaction hash.
-- asset.column = product_updated_at | UTC latest PDP product lifecycle timestamp.
-- asset.column = is_fwss_approved | Whether the latest FWSS approval event is approved.
-- asset.column = fwss_first_approved_block | First FWSS approval block, if any.
-- asset.column = fwss_first_approved_at | UTC first FWSS approval timestamp, if any.
-- asset.column = fwss_last_approval_block | Latest FWSS approval block, if any.
-- asset.column = fwss_last_approval_transaction_hash | Latest FWSS approval transaction hash, if any.
-- asset.column = fwss_last_approval_at | UTC latest FWSS approval timestamp, if any.
-- asset.column = registry_snapshot_block | Chain block used for name, description, active, and endorsement state.
-- asset.column = registry_fetched_at | UTC registry snapshot fetch timestamp.
-- asset.column = market_version | PoRep Market release line (v1 or v2).
-- asset.column = organization | Organization address that registered the PoRep provider.

-- asset.not_null = provider_type
-- asset.not_null = registry_address
-- asset.not_null = provider_id
-- asset.unique = provider_type, registry_address, provider_id

with params as (
    select 1598306400 as genesis_timestamp
),
registrations as (
    select
        if(contract_name = 'service_provider_registry', 'pdp', 'porep') as provider_type,
        address as registry_address,
        case contract_name
            when 'porep_sp_registry_v1' then 'v1'
            when 'porep_sp_registry_v2' then 'v2'
        end as market_version,
        cast(coalesce(args ->> 'providerId', args ->> 'provider') as bigint) as provider_id,
        lower(args ->> 'serviceProvider') as service_provider,
        lower(args ->> 'payee') as payee,
        lower(args ->> 'organization') as organization,
        block_number as registered_block,
        transaction_hash as registered_transaction_hash,
        to_timestamp(block_number * 30 + (select genesis_timestamp from params)) as registered_at
    from raw.riba_eth_logs_decoded
    where contract_name in ('service_provider_registry', 'porep_sp_registry_v1', 'porep_sp_registry_v2')
      and event_name = 'ProviderRegistered'
    qualify row_number() over (
        partition by provider_type, case when provider_type = 'porep' then registry_address end, provider_id
        order by block_number, log_index
    ) = 1
),
provider_removed as (
    select
        cast(json_extract_string(args, '$.providerId') as bigint) as provider_id,
        block_number as removed_block,
        log_index as removed_log_index,
        transaction_hash as removed_transaction_hash,
        to_timestamp(block_number * 30 + (select genesis_timestamp from params)) as removed_at,
        row_number() over (
            partition by cast(json_extract_string(args, '$.providerId') as bigint)
            order by block_number, log_index
        ) as row_num
    from raw.riba_eth_logs_decoded
    where contract_name = 'service_provider_registry'
      and event_name = 'ProviderRemoved'
),
product_events as (
    select
        cast(json_extract_string(args, '$.providerId') as bigint) as provider_id,
        cast(json_extract_string(args, '$.productType') as integer) as product_type,
        event_name,
        block_number,
        log_index,
        transaction_hash,
        args,
        to_timestamp(block_number * 30 + (select genesis_timestamp from params)) as event_at,
        row_number() over (
            partition by cast(json_extract_string(args, '$.providerId') as bigint), cast(json_extract_string(args, '$.productType') as integer)
            order by block_number desc, log_index desc
        ) as row_num
    from raw.riba_eth_logs_decoded
    where contract_name = 'service_provider_registry'
      and event_name in ('ProductAdded', 'ProductUpdated', 'ProductRemoved')
),
latest_pdp_product as (
    select
        provider_id,
        product_type,
        event_name,
        block_number as product_updated_block,
        log_index as product_updated_log_index,
        transaction_hash as product_updated_transaction_hash,
        event_at as product_updated_at,
        args
    from product_events
    where row_num = 1
      and product_type = 0
),
latest_pdp_capabilities as (
    select
        products.provider_id,
        json_extract_string(keys.value, '$') as capability_key,
        lower(json_extract_string(keys.value, '$')) as capability_key_normalized,
        json_extract_string(values.value, '$') as capability_value
    from latest_pdp_product as products,
        json_each(json_extract(products.args, '$.capabilityKeys')) as keys,
        json_each(json_extract(products.args, '$.capabilityValues')) as values
    where products.event_name != 'ProductRemoved'
      and keys.key = values.key
),
provider_capabilities as (
    select
        provider_id,
        json_group_object(capability_key, capability_value) as capabilities_json,
        max(case
            when capability_key_normalized = 'serviceurl' and capability_value like '0x%'
                then cast(from_hex(substr(capability_value, 3)) as varchar)
        end) as service_url,
        max(case
            when capability_key_normalized = 'location' and capability_value like '0x%'
                then cast(from_hex(substr(capability_value, 3)) as varchar)
        end) as location,
        max(case
            when capability_key_normalized = 'paymenttokenaddress'
                then lower(capability_value)
        end) as payment_token_address,
        max(case
            when capability_key_normalized = 'minpiecesizeinbytes'
                then try_cast(capability_value as bigint)
        end) as min_piece_size_bytes,
        max(case
            when capability_key_normalized = 'maxpiecesizeinbytes'
                then try_cast(capability_value as bigint)
        end) as max_piece_size_bytes,
        max(case
            when capability_key_normalized = 'storagepricepertibperday'
                then try_cast(capability_value as bigint)
        end) as storage_price_per_tib_per_day,
        max(case
            when capability_key_normalized = 'minprovingperiodinepochs'
                then try_cast(capability_value as bigint)
        end) as min_proving_period_epochs,
        max(case
            when capability_key_normalized = 'ipnipiece'
                then lower(capability_value) in ('0x1', '0x01')
        end) as supports_ipni_piece,
        max(case
            when capability_key_normalized = 'ipniipfs'
                then lower(capability_value) in ('0x1', '0x01')
        end) as supports_ipni_ipfs,
        max(case
            when capability_key_normalized = 'ipnipeerid'
                then lower(capability_value)
        end) as ipni_peer_id_hex,
        max(case
            when capability_key_normalized = 'capacitytib' and capability_value like '0x%'
                then cast(from_hex(substr(capability_value, 3)) as varchar)
        end) as capacity_tib_text,
        max(case
            when capability_key_normalized = 'capacitytib' and capability_value like '0x%'
                then try_cast(
                    nullif(
                        regexp_extract(cast(from_hex(substr(capability_value, 3)) as varchar), '([0-9]+(?:\\.[0-9]+)?)', 1),
                        ''
                    ) as double
                )
        end) as capacity_tib,
        max(case
            when capability_key_normalized = 'servicestatus' and capability_value like '0x%'
                then cast(from_hex(substr(capability_value, 3)) as varchar)
        end) as service_status
    from latest_pdp_capabilities
    group by 1
),
fwss_approval_events as (
    select
        cast(json_extract_string(args, '$.providerId') as bigint) as provider_id,
        event_name,
        block_number,
        log_index,
        transaction_hash,
        to_timestamp(block_number * 30 + (select genesis_timestamp from params)) as event_at,
        row_number() over (
            partition by cast(json_extract_string(args, '$.providerId') as bigint)
            order by block_number desc, log_index desc
        ) as latest_row_num
    from raw.riba_eth_logs_decoded
    where contract_name = 'filecoin_warm_storage_service'
      and event_name in ('ProviderApproved', 'ProviderUnapproved')
),
fwss_latest_approval as (
    select
        provider_id,
        event_name = 'ProviderApproved' as is_fwss_approved,
        block_number as fwss_last_approval_block,
        transaction_hash as fwss_last_approval_transaction_hash,
        event_at as fwss_last_approval_at
    from fwss_approval_events
    where latest_row_num = 1
),
fwss_first_approval as (
    select
        provider_id,
        block_number as fwss_first_approved_block,
        event_at as fwss_first_approved_at
    from (
        select
            cast(json_extract_string(args, '$.providerId') as bigint) as provider_id,
            block_number,
            log_index,
            to_timestamp(block_number * 30 + (select genesis_timestamp from params)) as event_at,
            row_number() over (
                partition by cast(json_extract_string(args, '$.providerId') as bigint)
                order by block_number, log_index
            ) as row_num
        from raw.riba_eth_logs_decoded
        where contract_name = 'filecoin_warm_storage_service'
          and event_name = 'ProviderApproved'
    )
    where row_num = 1
)
select
    registered.provider_type,
    registered.registry_address,
    registered.provider_id,
    info.name,
    info.description,
    registered.service_provider as provider_address,
    registered.payee,
    true as is_registered,
    removed.provider_id is not null as is_removed,
    removed.removed_block,
    removed.removed_transaction_hash,
    removed.removed_at,
    info.is_active as is_provider_active,
    info.is_endorsed,
    case products.product_type
        when 0 then 'PDP'
        else cast(products.product_type as varchar)
    end as product_type,
    removed.provider_id is null
        and coalesce(products.event_name != 'ProductRemoved', false) as offers_pdp_storage,
    capabilities.service_url,
    capabilities.location,
    nullif(regexp_extract(capabilities.location, '(^|;)C=([^;]+)', 2), '') as location_country_code,
    nullif(regexp_extract(capabilities.location, '(^|;)ST=([^;]+)', 2), '') as location_region,
    nullif(regexp_extract(capabilities.location, '(^|;)L=([^;]+)', 2), '') as location_city,
    capabilities.payment_token_address,
    capabilities.min_piece_size_bytes,
    capabilities.max_piece_size_bytes,
    capabilities.storage_price_per_tib_per_day,
    capabilities.min_proving_period_epochs,
    capabilities.supports_ipni_piece,
    capabilities.supports_ipni_ipfs,
    capabilities.ipni_peer_id_hex,
    capabilities.capacity_tib_text,
    capabilities.capacity_tib,
    capabilities.service_status,
    capabilities.capabilities_json,
    registered.registered_block,
    registered.registered_transaction_hash,
    registered.registered_at,
    products.product_updated_block,
    products.product_updated_transaction_hash,
    products.product_updated_at,
    coalesce(fwss_latest.is_fwss_approved, false) as is_fwss_approved,
    fwss_first.fwss_first_approved_block,
    fwss_first.fwss_first_approved_at,
    fwss_latest.fwss_last_approval_block,
    fwss_latest.fwss_last_approval_transaction_hash,
    fwss_latest.fwss_last_approval_at,
    info.block_number as registry_snapshot_block,
    info.fetched_at as registry_fetched_at
from registrations as registered
left join raw.rpc_providers as info
    on registered.provider_id = info.provider_id
left join provider_removed as removed
    on registered.provider_id = removed.provider_id
   and removed.row_num = 1
left join latest_pdp_product as products
    on registered.provider_id = products.provider_id
left join provider_capabilities as capabilities
    on registered.provider_id = capabilities.provider_id
left join fwss_latest_approval as fwss_latest
    on registered.provider_id = fwss_latest.provider_id
left join fwss_first_approval as fwss_first
    on registered.provider_id = fwss_first.provider_id
where registered.provider_type = 'pdp'
union all by name
select provider_type, registry_address, market_version, provider_id, organization, registered_block, registered_transaction_hash, registered_at
from registrations
where provider_type = 'porep'
