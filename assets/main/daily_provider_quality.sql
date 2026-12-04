-- asset.description = Daily Dealbot probe outcomes and onchain PDP proving per service provider. Probes are not client traffic. Check types with no observations for a provider and date are NULL.

-- asset.column = proving_proofs | Accepted onchain PDP proofs of FWSS data sets. Null when onchain logs through the date are not fully decoded or the provider has no proving data set.
-- asset.column = proving_periods_closed | Proving periods closed onchain on the date, faulted or proven. Null under the same conditions as proving_proofs.
-- asset.column = proving_periods_faulted | Proving periods recorded as faulted when closed on the date; missed periods remain uncounted until closure. Null under the same conditions as proving_proofs.

-- asset.not_null = date
-- asset.assert = storage_successes <= storage_checks
-- asset.assert = retrieval_successes <= retrieval_checks
-- asset.assert = pull_successes <= pull_checks
-- asset.assert = sampled_retrieval_successes <= sampled_retrieval_checks
-- asset.assert = sampled_car_successes <= sampled_car_checks
-- asset.assert = sampled_ipni_successes <= sampled_ipni_checks
-- asset.assert = sampled_block_fetch_successes <= sampled_block_fetch_checks
-- asset.assert = proving_periods_faulted <= proving_periods_closed

select *
from model.foc_daily_provider_checks
order by date desc, provider_id
