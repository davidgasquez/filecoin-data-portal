-- asset.description = Solstice quarters with bound FPV, share submission, and gate outcome.

-- asset.column = bound_volume_atto_usd | SRA aggregated FPV (posts and corrections, removals never deducted), in atto-USD; NULL until bound.
-- asset.column = shares_total_atto_usd | USD total over admitted recipients in the observed share map.
-- asset.column = gate_threshold_atto_usd | Threshold applied (base * stepRatio^steps, FixedU18 floor math), in atto-USD; NULL if arithmetic exceeds HUGEINT.

select * replace (
    -- Parquet has no HUGEINT (exported as lossy DOUBLE); DECIMAL(38,0) keeps atto amounts exact.
    bound_volume_atto_usd::decimal(38, 0) as bound_volume_atto_usd,
    shares_total_atto_usd::decimal(38, 0) as shares_total_atto_usd,
    gate_threshold_atto_usd::decimal(38, 0) as gate_threshold_atto_usd
)
from model.foc_service_quarters
