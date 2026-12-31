# Media Image Delivery & Rendering Optimization

## Scope

This document records the image-delivery work in PR #271. The shared renderer is
used for first-party remote image references; video playback and external
third-party image hosts keep their own delivery contracts.

## Implemented client path

- `AppImageLoader` is the shared Flutter renderer for R2 keys, authorized
  legacy media references, and ordinary HTTPS images.
- `resolveMediaDownloadUrl` coalesces concurrent resolution requests for the
  same stable media reference. Multiple feed cards/avatars no longer race
  separate Worker/Functions URL lookups for that reference.
- `CachedNetworkImage` supplies Flutter memory caching and persistent file
  caching. Its cache key is the stable media reference, never the short-lived
  signed URL. Rotating a signature therefore does not invalidate a downloaded
  image or persist a bearer URL as the disk-cache identity.
- The rendered image is decoded near its physical display size using the
  layout constraints and device pixel ratio. Callers can override the decode
  width/height for known card sizes.
- Optional `thumbnailUrl` renders a low-resolution derivative beneath the
  full image while the original resolves/downloads. Chat bubbles and the
  group media gallery now pass the original and thumbnail separately where
  both references exist.
- `prefetchAppImage` preloads a specific image into the same image provider
  cache. Kirari prefetches only the next reel cover, rather than eagerly
  downloading the full feed.
- Existing ListView/GridView/PageView builders remain responsible for lazy
  widget construction; the shared renderer does not create an eager page-wide
  image queue.

## Cache invalidation

R2 media keys are UUID-based and immutable. Replacing an avatar, cover, or post
image creates a new key, which naturally produces a new cache entry. Signed URL
resolution entries remain expiry-aware and are invalidated when image loading
fails, after which the Worker can issue a fresh signature.

## Formats and server-side variants

The Worker accepts JPEG, PNG, WebP and GIF image objects. The existing
compression stage resizes/compresses still images before upload and preserves
animated GIF bytes. The renderer uses the available thumbnail references (for
example chat derivatives and anime catalogue thumbnails) when supplied.

This client change does **not** claim that every generic upload now receives
server-generated thumbnail/medium/AVIF variants. The current Worker does not
have a configured image-transformation binding or a generic derivative
generation pipeline for every media domain. AVIF conversion is not enabled
because the current upload validation and cross-platform decode path have not
been verified for it. These remain explicit gaps for full session acceptance,
not silently assumed capabilities.

## Validation still required

- Run Flutter analyze and the targeted image/media tests.
- Run Worker validation and the complete PR CI matrix.
- Measure cold/warm image load latency, duplicate requests, disk-cache reuse,
  and peak decoded-image memory on representative Android devices.
- Confirm generic upload derivative generation and AVIF/WebP negotiation before
  claiming those requirements as complete.
