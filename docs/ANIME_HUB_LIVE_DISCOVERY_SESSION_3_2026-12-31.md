# Anime Hub — Session 3: Live Discovery & Catalog Engine

**Date:** 2026-12-31  
**Branch:** `audit/anime-hub-complete-architecture`  
**PR:** #272

## Implemented

- Tightened in-memory catalog TTLs: latest and airing refresh every 20/15 minutes; trending and current-season every 30 minutes; popular every hour; top-rated and upcoming every six hours.
- Current-season cache keys now include the actual calendar year and season in both memory and Firestore cache tiers. A season rollover therefore cannot reuse the previous season's catalog under the same key.
- Durable Firestore fallback results for anime pages and details are now explicitly marked `fromCache: true`, allowing the existing UI cache indicator to distinguish stale fallback from a successful live fetch.
- Added regression tests for season-boundary cache rotation and the real Jikan query semantics for latest, current season, upcoming, trending and popular.

## Discovery source semantics

- Jikan Latest uses the live anime index, restricted to currently airing titles and sorted by start date descending.
- Current season uses Jikan's live `seasons/now` endpoint.
- Upcoming uses Jikan's live `seasons/upcoming` endpoint.
- Trending, popular, top-rated and airing use distinct Jikan ranking filters/endpoints.
- AniList independently maps trending/popularity/score/status/current-season/upcoming to GraphQL sort and filter arguments; current season derives its season and year from the actual current date.

## Cache and pagination boundaries

- Fresh memory-cache entries remain TTL-bound; expired entries are refetched while online.
- If the live provider fails and an expired memory or durable entry is used as an outage fallback, it is surfaced as cached data rather than silently represented as a fresh response.
- Page numbers and `hasNextPage` remain provider-driven. List pagination merges by canonical anime ID, dropping duplicates that appear across pages.
- Provider chain retains typed rate-limit, malformed-data, timeout and availability failures and tries its backup for transient provider failures.

## Validation boundary

This document records implementation and added regression coverage. It does not claim CI success until the workflows for the final Session 3 commit complete. It does not claim a live production API test or production deployment.
