-- asset.description = PoRep Market deals on V1 and V2 with lifecycle events and linked Filecoin Pay rails.

-- asset.depends = raw.riba_eth_logs_decoded

-- asset.column = market_version | PoRep Market release line (v1 or v2).
-- asset.column = market_address | PoRep Market proxy address.
-- asset.column = deal_id | Deal identifier, unique per market address.
-- asset.column = client | Client address.
-- asset.column = provider_id | Storage provider actor ID.
-- asset.column = total_deal_size | Proposed deal size in bytes.
-- asset.column = manifest_location | Manifest location at creation.
-- asset.column = required_retrievability_bps | Required retrievability in basis points, null when no SLA is set.
-- asset.column = required_bandwidth_bytes_per_second | Required bandwidth in bytes per second (V1 Mbps converted), null when no SLA is set.
-- asset.column = required_latency_ms | Required latency in milliseconds, null when no SLA is set.
-- asset.column = required_indexing_pct | Required indexing percentage, null when no SLA is set.
-- asset.column = created_block | Creation block number (V1 DealProposalCreated, V2 DealCreated).
-- asset.column = created_at | UTC creation timestamp.
-- asset.column = accepted_at | UTC acceptance timestamp, if any.
-- asset.column = rejected_at | UTC rejection timestamp, if any.
-- asset.column = v1_completed_at | UTC V1 DealCompleted timestamp (capacity committed, payment readiness), not a payment activation.
-- asset.column = payment_activated_at | UTC V2 PaymentActivated timestamp, if any.
-- asset.column = payment_activated_date | UTC V2 PaymentActivated date, if any.
-- asset.column = rail_max_rate_per_epoch | V2 maximum rail rate per epoch emitted on payment activation, in token base units.
-- asset.column = service_start_epoch | V2 service start epoch emitted on payment activation.
-- asset.column = service_end_epoch | V2 service end epoch emitted on payment activation.
-- asset.column = finalized_at | UTC V2 DealFinalized timestamp, if any.
-- asset.column = terminated_at | UTC DealTerminated timestamp, if any.
-- asset.column = terminated_end_epoch | End epoch emitted on termination, if any.
-- asset.column = ended_date | UTC date of the first finalization or termination, if any.
-- asset.column = rail_id | Filecoin Pay rail from the latest RailIdUpdated event, if any.
-- asset.column = rail_linked_at | UTC timestamp of the latest RailIdUpdated event, if any.

-- asset.not_null = market_version
-- asset.not_null = market_address
-- asset.not_null = deal_id
-- asset.not_null = provider_id
-- asset.not_null = created_at
-- asset.assert = market_version = 'v2' or payment_activated_at is null
-- asset.assert = market_version = 'v1' or v1_completed_at is null
-- asset.unique = market_address, deal_id

with events as (
    select
        right(contract_name, 2) as market_version,
        address as market_address,
        cast(args ->> 'dealId' as ubigint) as deal_id,
        event_name,
        args,
        block_number,
        log_index,
        make_timestamp((block_number * 30 + 1598306400) * 1000000) as event_at,
        file_date
    from raw.riba_eth_logs_decoded
    where contract_name in ('porep_market_v1', 'porep_market_v2')
      and args ->> 'dealId' is not null
),
lifecycle as (
    select
        market_address,
        deal_id,
        min(event_at) filter (where event_name = 'DealAccepted') as accepted_at,
        min(event_at) filter (where event_name = 'DealRejected') as rejected_at,
        min(event_at) filter (where event_name = 'DealCompleted') as v1_completed_at,
        min(event_at) filter (where event_name = 'PaymentActivated') as payment_activated_at,
        min(file_date) filter (where event_name = 'PaymentActivated') as payment_activated_date,
        arg_min(cast(args ->> 'railMaxRatePerEpoch' as hugeint), block_number) filter (where event_name = 'PaymentActivated') as rail_max_rate_per_epoch,
        arg_min(cast(args ->> 'serviceStartEpoch' as bigint), block_number) filter (where event_name = 'PaymentActivated') as service_start_epoch,
        arg_min(cast(args ->> 'serviceEndEpoch' as bigint), block_number) filter (where event_name = 'PaymentActivated') as service_end_epoch,
        min(event_at) filter (where event_name = 'DealFinalized') as finalized_at,
        min(event_at) filter (where event_name = 'DealTerminated') as terminated_at,
        arg_min(cast(args ->> 'endEpoch' as bigint), block_number) filter (where event_name = 'DealTerminated') as terminated_end_epoch,
        min(file_date) filter (where event_name in ('DealFinalized', 'DealTerminated')) as ended_date,
        arg_max(cast(args ->> 'railId' as bigint), (block_number, log_index)) filter (where event_name = 'RailIdUpdated') as rail_id,
        max(event_at) filter (where event_name = 'RailIdUpdated') as rail_linked_at
    from events
    group by 1, 2
),
created as (
    select
        market_version,
        market_address,
        deal_id,
        lower(args ->> 'client') as client,
        cast(args ->> 'provider' as ubigint) as provider_id,
        cast(args ->> 'totalDealSize' as hugeint) as total_deal_size,
        args ->> 'manifestLocation' as manifest_location,
        nullif(cast(args -> 'requirements' ->> 'retrievabilityBps' as integer), 0) as required_retrievability_bps,
        nullif(coalesce(
            cast(args -> 'requirements' ->> 'bandwidthBytesPerSecond' as bigint),
            cast(args -> 'requirements' ->> 'bandwidthMbps' as bigint) * 125000
        ), 0) as required_bandwidth_bytes_per_second,
        nullif(cast(args -> 'requirements' ->> 'latencyMs' as integer), 0) as required_latency_ms,
        nullif(cast(args -> 'requirements' ->> 'indexingPct' as integer), 0) as required_indexing_pct,
        block_number as created_block,
        event_at as created_at
    from events
    where event_name in ('DealProposalCreated', 'DealCreated')
    qualify row_number() over (partition by market_address, deal_id order by block_number, log_index) = 1
)
select
    created.market_version,
    created.market_address,
    created.deal_id,
    created.client,
    created.provider_id,
    created.total_deal_size,
    created.manifest_location,
    created.required_retrievability_bps,
    created.required_bandwidth_bytes_per_second,
    created.required_latency_ms,
    created.required_indexing_pct,
    created.created_block,
    created.created_at,
    lifecycle.accepted_at,
    lifecycle.rejected_at,
    lifecycle.v1_completed_at,
    lifecycle.payment_activated_at,
    lifecycle.payment_activated_date,
    lifecycle.rail_max_rate_per_epoch,
    lifecycle.service_start_epoch,
    lifecycle.service_end_epoch,
    lifecycle.finalized_at,
    lifecycle.terminated_at,
    lifecycle.terminated_end_epoch,
    lifecycle.ended_date,
    lifecycle.rail_id,
    lifecycle.rail_linked_at
from created
left join lifecycle using (market_address, deal_id)
order by created_at desc
