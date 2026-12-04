-- asset.description = Warm storage data sets.

-- asset.column = storage_history | Sparse end-of-day stored pieces and bytes plus added and removed byte flows, ordered by date.

select
    data_set_id,
    owner,
    provider_id,
    provider_address,
    payee,
    pdp_rail_id,
    cache_miss_rail_id,
    cdn_rail_id,
    has_cdn,
    created_block,
    created_at,
    billing_started_block,
    billing_started_at,
    billing_terminated_block,
    billing_terminated_at,
    settlement_end_epoch,
    settlement_end_at,
    source,
    metadata,
    with_ipfs_indexing,
    is_cdn_enabled,
    is_deleted,
    api_updated_at_block,
    api_indexed_block,
    api_observed_at,
    history.storage_history,
    storage_provider_attribution_safe
from model.foc_data_sets
left join (
    select data_set_id, list(struct_pack(
        date := date, pieces := stored_pieces, bytes := stored_bytes,
        added := added_bytes, removed := removed_bytes
    ) order by date) as storage_history
    from model.foc_daily_data_set_storage group by data_set_id
) as history using (data_set_id)
order by billing_started_at
