-- asset.description = Solstice quarters with calculated, posted, and bound FPV, share submission, and gate outcome.

-- asset.column = bound_volume_atto_usd | SRA aggregated FPV (posts and corrections, removals never deducted), in atto-USD; NULL until bound.
-- asset.column = shares_total_atto_usd | USD total over admitted recipients in the observed share map.
-- asset.column = gate_threshold_atto_usd | Threshold applied (base * stepRatio^steps, FixedU18 floor math), in atto-USD; NULL if arithmetic exceeds HUGEINT.
-- asset.column = calculated_volume_atto_usd | Sum of their recomputed FPV, in atto-USD; NULL if any of them is unknown or none was admitted.
-- asset.column = posted_volume_atto_usd | Sum of initial posted volumes before corrections, in atto-USD; NULL if none posted.

select
    q.* replace (
        q.bound_volume_atto_usd::decimal(38, 0) as bound_volume_atto_usd,
        q.shares_total_atto_usd::decimal(38, 0) as shares_total_atto_usd,
        q.gate_threshold_atto_usd::decimal(38, 0) as gate_threshold_atto_usd
    ),
    v.volume_as_of_block,
    v.is_volume_complete,
    v.orchestrators,
    v.calculated_volume_atto_usd::decimal(38, 0) as calculated_volume_atto_usd,
    v.posting_orchestrators,
    v.posted_volume_atto_usd::decimal(38, 0) as posted_volume_atto_usd
from model.foc_service_quarters as q
left join model.foc_quarterly_volumes as v using (quarter)
order by q.quarter desc
