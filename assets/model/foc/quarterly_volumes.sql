-- asset.description = Recomputed and posted Filecoin Pay Volume per Solstice quarter, summed over orchestrators, in exact atto-USD.

-- asset.depends = model.foc_orchestrator_quarterly_volumes
-- asset.depends = model.foc_orchestrator_quarterly_postings

-- asset.column = quarter | Solstice quarter number (1 = activation quarter).
-- asset.column = volume_as_of_block | Last epoch counted in the calculated volume (coverage capped at the quarter end).
-- asset.column = is_volume_complete | Whether source coverage reaches the quarter end.
-- asset.column = orchestrators | Orchestrators admitted at the quarter end, the ones that can post.
-- asset.column = calculated_volume_atto_usd | Sum of their recomputed FPV, in atto-USD; NULL if any of them is unknown or none was admitted.
-- asset.column = posting_orchestrators | Orchestrators with an observed VolumePosted for the quarter.
-- asset.column = posted_volume_atto_usd | Sum of initial posted volumes before corrections, in atto-USD; NULL if none posted.

-- asset.not_null = quarter
-- asset.not_null = orchestrators
-- asset.not_null = posting_orchestrators
-- asset.assert = orchestrators > 0 or calculated_volume_atto_usd is null
-- asset.unique = quarter
-- asset.assert = (posted_volume_atto_usd is null) = (posting_orchestrators = 0)

with calculated as (
    select
        quarter,
        min(as_of_block) as volume_as_of_block,
        bool_and(is_complete) as is_volume_complete,
        count(*) filter (where not is_removed_in_quarter) as orchestrators,
        if(
            bool_or(volume_atto_usd is null and not is_removed_in_quarter),
            null,
            coalesce(sum(volume_atto_usd) filter (where not is_removed_in_quarter), 0::hugeint)
        ) as calculated_volume_atto_usd
    from model.foc_orchestrator_quarterly_volumes
    group by quarter
),
posted as (
    select
        quarter,
        count(posted_volume_atto_usd) as posting_orchestrators,
        sum(posted_volume_atto_usd) as posted_volume_atto_usd
    from model.foc_orchestrator_quarterly_postings
    group by quarter
)
select
    quarter,
    c.volume_as_of_block,
    c.is_volume_complete,
    coalesce(c.orchestrators, 0) as orchestrators,
    if(c.orchestrators > 0, c.calculated_volume_atto_usd, null) as calculated_volume_atto_usd,
    coalesce(p.posting_orchestrators, 0) as posting_orchestrators,
    p.posted_volume_atto_usd
from calculated as c
full join posted as p using (quarter)
order by quarter desc
