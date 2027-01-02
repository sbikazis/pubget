# Anime Hub — Session 2: Data Engine & Provider Architecture

**Date:** 2026-12-31  
**Branch:** `audit/anime-hub-complete-architecture`  
**PR:** #272  
**Status:** implementation committed; GitHub Actions validation is queued at the time of this report.

## Changes implemented

### 1. Provider-chain result integrity
- Added an explicit `unavailable` provider status.
- Provider status now changes to `primary` or `secondary` only after that provider returns successful data.
- If every provider fails, the status is `unavailable`; a failed AniList attempt is no longer represented as a successful secondary-provider response.
- The most recent provider failure is retained. A thrown exception from the backup provider can no longer leave the earlier provider's failure as the returned result.
- MAL not-found remains a permanent result for ordinary numeric IDs. Not-found fallback is enabled for explicitly namespaced AniList-native anime IDs and their character/staff reads.

### 2. Canonical anime identity
- AniList records with `idMal` continue to use the MAL ID as the canonical ID.
- AniList-only records now use `anilist:<id>` instead of an unqualified numeric ID. This prevents an AniList native ID from being mistaken for an unrelated MAL ID with the same number.
- Detail, character, staff and batch-summary lookup paths understand the namespace.
- Jikan declines batches containing explicitly namespaced AniList IDs with a transient provider-routing failure so the chain can ask AniList to resolve them.
- Legacy unprefixed numeric native IDs remain ambiguous because the previous schema did not persist provider provenance. They continue to resolve MAL-first for compatibility. No destructive automatic migration is safe without reconciling each stored ID against its original provider; this limitation is explicitly recorded in the rebuild contract.

### 3. Malformed response handling
- Jikan page/list adapters reject non-list `data` envelopes; page responses also require pagination metadata.
- Jikan detail records distinguish a true null/not-found response from a non-null malformed record.
- Jikan pages/lists with non-empty raw data but no valid mapped records return `MalformedDataError`, not an empty successful result.
- AniList media pages require valid `Page`, `pageInfo.currentPage`, `pageInfo.hasNextPage` and list-shaped `media`.
- AniList detail records with an identity/title mapping failure return `MalformedDataError`, not not-found.
- AniList pages with non-empty media but no valid mapped anime return `MalformedDataError`.
- AniList batch summaries reject malformed media payloads rather than coercing them into empty arrays.
- Both providers fail a summary batch if any chunk fails; they no longer return a partial successful list as if hydration completed.
- Invalid canonical summary IDs return typed validation failures instead of being silently ignored.

## Regression coverage added

- Provider chain reports unavailable when all providers fail.
- Provider chain preserves the last thrown provider failure.
- Permanent MAL not-found does not contact AniList.
- Namespaced AniList-only anime detail IDs fall through to AniList.
- Namespaced AniList summary IDs use only the native ID query.
- Legacy numeric ID summary fallback remains covered.
- Jikan malformed page/detail envelopes, missing pagination and all-invalid pages return typed failures.
- Jikan summary batches containing namespaced AniList IDs request provider failover.
- Partial AniList summary batches fail rather than exposing incomplete hydration as success.
- Invalid summary IDs fail validation instead of becoming empty success.
- AniList missing pagination fields and malformed detail records return typed failures.
- AniList mapping tests cover alternate titles, Japanese/native title, season/year and sequel/prequel relations.
- AniList malformed page envelopes return typed failures.

## Validation boundary

GitHub Actions workflows were observed queued for the current PR head. Until they complete, this report does **not** claim Flutter analyze/tests or builds passed. No live Jikan/AniList service test or production Firebase/Worker deployment is claimed.

## Remaining identity boundary

The new canonical ID contract is collision-safe for newly mapped AniList-only records. Existing unprefixed numeric records may be either MAL IDs or historical AniList-native IDs; because their provenance is not persisted, automatic conversion could silently change the referenced anime. That legacy population requires an evidence-backed reconciliation/migration before it can be declared fully normalized.
