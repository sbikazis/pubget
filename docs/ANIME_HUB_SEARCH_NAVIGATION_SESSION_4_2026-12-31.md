# Anime Hub — Session 4: Search, Filters & Navigation

**Date:** 2026-12-31  
**Branch:** `audit/anime-hub-complete-architecture`  
**PR:** #272

## Implemented

- Search requests preserve the selected sort rather than silently resetting to popularity whenever the text or filters change.
- Added visible, localized sort controls for popularity, title, recently updated and favorites. Non-default sorting is treated as an active search constraint, and Reset restores the default.
- Search mode now clears stale catalog, latest and studio-browse scope before issuing the query. A search started from a studio page can no longer be accidentally routed to the old studio listing.
- Jikan search forwards type values using the provider's wire format and applies season/year constraints as inclusive date bounds even when a text query is present.
- AniList search forwards season/year together with text, genre, studio, type, status, age and score constraints, and honors the selected sort order.
- Local relevance ranking now explicitly includes Japanese and Arabic canonical title fields in addition to alternative title aliases.
- Registered `/anime/search` as a dedicated route and connected it to `AnimeSearchPage`. Previously the generic two-segment `/anime/{id}` rule could interpret `/anime/search` as an anime detail ID. The canonical `/anime/{id}` detail route remains unchanged and preserves namespaced IDs.
- Existing paginated list merges pages by canonical ID and retains provider-driven `hasNextPage`; search results continue using the shared retry, loading-more and page-failure states.

## Regression coverage added/updated

- Jikan query tests for type wire values and combined text + season/year filters.
- AniList GraphQL variable tests for combined search filters and selected sort.
- Provider tests for sort preservation and clearing a previous studio browse scope before search.
- Japanese and Arabic title matching tests.
- Router tests for dedicated anime search and namespaced anime detail links.
- Search filter sheet widget coverage for selecting and applying sort.

## Validation boundary

Implementation and regression tests are committed to PR #272. CI for the final Session 4 head must complete successfully before this session is accepted. No claim is made here about production API behavior or a live device run.
