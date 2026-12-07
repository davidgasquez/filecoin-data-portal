-- asset.description = Solstice quarters with calculated, posted, and bound FPV, share submission, and gate outcome.

-- asset.depends = model.foc_service_quarters
-- asset.depends = model.foc_quarterly_volumes

-- asset.column = quarter | Solstice quarter number (1 = activation quarter).
-- asset.column = start_block | First epoch of the quarter.
-- asset.column = end_block | Last epoch of the quarter.
-- asset.column = posting_start_block | First epoch of the posting window (the next quarter start).
-- asset.column = verification_start_block | First epoch of the verification (correction) window.
-- asset.column = bound_block | First epoch when posted volumes are bound.
-- asset.column = as_of_block | Last epoch covered by contiguous decoded source logs (capped at UTC yesterday).
-- asset.column = is_bound | Whether source coverage reaches the bound epoch.
-- asset.column = bound_volume_atto_usd | SRA aggregated FPV (posts and corrections, removals never deducted), in atto-USD; NULL until bound.
-- asset.column = shares_submitted_at | Observed SharesSubmitted timestamp; all-zero submissions emit no event.
-- asset.column = share_recipients | Recipients in the observed submitted share map.
-- asset.column = shares_total_atto_usd | USD total over admitted recipients in the observed share map.
-- asset.column = gate_checked_at | Observed SWA gate check timestamp; quarter 1 is never gated.
-- asset.column = gate_passed | Whether the bound FPV met the gate threshold; NULL if not checked.
-- asset.column = gate_steps | Gate steps after the check.
-- asset.column = gate_threshold_atto_usd | Threshold applied (base * stepRatio^steps, FixedU18 floor math), in atto-USD; NULL if arithmetic exceeds HUGEINT.
-- asset.column = volume_as_of_block | Last epoch counted in the calculated volume (coverage capped at the quarter end).
-- asset.column = is_volume_complete | Whether source coverage reaches the quarter end.
-- asset.column = orchestrators | Orchestrators admitted at the quarter end, the ones that can post.
-- asset.column = calculated_volume_atto_usd | Sum of their recomputed FPV, in atto-USD; NULL if any of them is unknown or none was admitted.
-- asset.column = posting_orchestrators | Orchestrators with an observed VolumePosted for the quarter.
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
