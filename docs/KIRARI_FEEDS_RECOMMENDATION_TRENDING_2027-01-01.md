# Kirari — Feeds, Recommendation & Trending Engine

Date: 2027-01-01  
PR: #273  
Branch: `audit/kirari-complete-system-rebuild`

## Implementation

### For You
- Server-side ranking remains independent from the Following and Trending strategies.
- Candidate relevance now consumes per-viewer weighted interests for Anime, Characters, Hashtags, Audio and content category, alongside creator/social relevance, freshness, completion, qualified watch duration, replay, engagement and negative feedback.
- Server-verified playback heartbeats contribute watch-time signals. Completion and replay contribute stronger positive signals; a server-observed early skip and explicit Not Interested action contribute negative signals.
- Like, save, share, comment and creator-profile visits contribute bounded interest updates. Client-supplied watch percentages and scores are never accepted as ranking evidence.
- Exploration remains in the locked 10–30% band (default 20%). Diversity caps remain creator 2, Anime 2, Character 3, Audio 2 and Hashtag 3 per selected page.
- Seen history is written only after server-credited qualified playback, not on feed fetch or prefetch. Entries expire after 30 days; an expired entry is treated as unseen and refreshed on the next qualified view. Reset clears the full seen history.

### Following
- Uses the server-side Respect/follow relationship graph and queries followed creators in Firestore-sized chunks.
- Orders the followed creators' published reels by publication time with a stable document tie-breaker and cursor. It does not reuse the For You recommendation score.
- Privacy, block, mute and not-interested filters are applied before a page is returned.

### Trending
- Replaces the lifetime/cumulative engagement proxy with 15-minute velocity buckets.
- The score uses a rolling 1-hour window and a rolling 24-hour window: recent-hour activity receives higher weight, while the 24-hour window smooths short bursts. Completion quality and negative feedback adjust the score.
- The existing Cloudflare Worker minute cron invokes a refresh every 15 minutes (not a Firebase scheduled Function, so it does not depend on the Firebase billing plan). It walks published reels in bounded 500-document pages using a persisted cursor, prunes expired buckets and refreshes the indexed score, so expired activity falls out of Trending.
- Feed reads only consider positive current velocity scores and recompute the score from the actual bucket timestamps.

### Recommendation profile reset
- Added authenticated callable `resetKirariRecommendationProfile`, Worker routing and Flutter repository support.
- Settings now exposes a localized confirmation action.
- Reset deletes learned `kirariInterests`, qualified-playback `kirariSeen` history and the active playback marker.
- Explicit user controls are preserved: muted creators and reels marked Not Interested are not deleted.

## Verification added

- Weighted interest ranking tests across Anime, Character, Audio and category signals.
- Rolling-window tests proving activity older than 24 hours contributes zero.
- Bucket-pruning and quality-weighted score tests.
- Scheduled refresh tests for expired bucket pruning and indexed score updates.
- Following pagination test now asserts a publication-time social timeline.
- Recommendation reset test verifies that learned interests and seen history are deleted while explicit controls remain.
- Worker callable route list includes the authenticated reset endpoint.

## Acceptance boundaries

- The ranker is a deterministic, server-side heuristic, not a trained ML model.
- Relationship and candidate scans remain bounded by the existing safe query envelopes. Requests that exceed those envelopes fail explicitly rather than silently returning incomplete privacy or relationship results.
- Source and deterministic CI tests do not prove deployed scheduler execution or production-scale ranking. The scheduled refresh and Worker/Functions deployment must be verified in an environment where the required Firebase billing/runtime is enabled.
- Final acceptance requires all relevant GitHub Actions checks to pass on the final PR head and a deployed runtime check for the scheduled refresh and reset callable.
