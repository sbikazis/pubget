import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../media/media_reference.dart';

/// Network image renderer for signed Cloudflare R2 URLs and existing HTTPS
/// media URLs. The stable media reference is used as the disk-cache key, so
/// rotating short-lived signed URLs do not cause the same image to download
/// again. Signed URL strings themselves are never persisted as cache keys.
class AppImageLoader extends StatefulWidget {
  const AppImageLoader({
    required this.imageUrl,
    this.thumbnailUrl,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
    this.memCacheWidth,
    this.memCacheHeight,
    this.borderRadius,
    this.placeholder,
    this.errorWidget,
    this.urlResolver,
    super.key,
  });

  final String imageUrl;
  /// Optional low-resolution image shown underneath the full image while it
  /// resolves/downloads. It should be a distinct small derivative, not the
  /// original URL repeated.
  final String? thumbnailUrl;
  final double? width;
  final double? height;
  final BoxFit fit;
  final int? memCacheWidth;
  final int? memCacheHeight;
  final BorderRadius? borderRadius;
  final Widget? placeholder;
  final Widget? errorWidget;

  /// Overridable in tests. Production uses the shared, cache-aware resolver.
  final Future<String?> Function(String reference)? urlResolver;

  @override
  State<AppImageLoader> createState() => _AppImageLoaderState();
}

class _AppImageLoaderState extends State<AppImageLoader> {
  static const int _maxRefreshAttempts = 2;

  late Future<String?> _resolvedUrl;
  int _refreshAttempts = 0;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(AppImageLoader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageUrl != widget.imageUrl) _resolve();
  }

  Future<String?> _resolveUrl(String reference) =>
      widget.urlResolver?.call(reference) ?? resolveMediaDownloadUrl(reference);

  void _resolve() {
    _refreshAttempts = 0;
    _resolvedUrl = _resolveUrl(widget.imageUrl);
  }

  void _refreshUrl() {
    if (!mounted || _refreshAttempts >= _maxRefreshAttempts) return;
    _refreshAttempts++;
    final reference = widget.imageUrl;
    invalidateMediaUrl(reference);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.imageUrl != reference) return;
      setState(() {
        _resolvedUrl = _resolveUrl(reference);
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final fallback = widget.errorWidget ??
        ColoredBox(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: const Center(child: Icon(Icons.broken_image_outlined)),
        );
    final loading = widget.placeholder ??
        ColoredBox(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: Center(
            child: Icon(
              Icons.image_outlined,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        );

    final thumbnail = widget.thumbnailUrl?.trim();
    final hasThumbnail = thumbnail != null &&
        thumbnail.isNotEmpty &&
        thumbnail != widget.imageUrl.trim();

    return ClipRRect(
      borderRadius: widget.borderRadius ?? BorderRadius.zero,
      child: Stack(
        // Preserve the incoming constraints: some callers (for example,
        // horizontally scrolling anime cards) intentionally leave height
        // unconstrained and let the image's intrinsic/aspect-ratio content
        // determine its size. StackFit.expand asserts in those layouts.
        fit: StackFit.loose,
        children: [
          if (hasThumbnail)
            _ResolvedThumbnail(
              reference: thumbnail,
              width: widget.width,
              height: widget.height,
              fit: widget.fit,
              urlResolver: _resolveUrl,
              fallback: loading,
            )
          else
            loading,
          FutureBuilder<String?>(
            future: _resolvedUrl,
            builder: (context, snapshot) {
              final url = snapshot.data;
              if (snapshot.connectionState != ConnectionState.done) {
                // Never expand into an unbounded height. Horizontal poster
                // rails often provide width only; the loading placeholder
                // must keep a finite, content-sized footprint until the
                // resolved image supplies its intrinsic dimensions.
                return SizedBox(
                  width: widget.width,
                  height: widget.height,
                  child: loading,
                );
              }
              if (url == null) {
                _refreshUrl();
                return fallback;
              }

              return LayoutBuilder(
                builder: (context, constraints) {
                  final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;
                  final logicalWidth = widget.width ??
                      (constraints.hasBoundedWidth ? constraints.maxWidth : null);
                  final logicalHeight = widget.height ??
                      (constraints.hasBoundedHeight ? constraints.maxHeight : null);
                  final cacheWidth = widget.memCacheWidth ??
                      (logicalWidth != null &&
                              logicalWidth.isFinite &&
                              logicalWidth > 0
                          ? (logicalWidth * dpr).ceil()
                          : null);
                  final cacheHeight = cacheWidth == null
                      ? widget.memCacheHeight ??
                          (logicalHeight != null &&
                                  logicalHeight.isFinite &&
                                  logicalHeight > 0
                              ? (logicalHeight * dpr).ceil()
                              : null)
                      : null;

                  return CachedNetworkImage(
                    imageUrl: url,
                    // Stable object reference, not the expiring signed URL.
                    cacheKey: widget.imageUrl.trim(),
                    width: widget.width,
                    height: widget.height,
                    fit: widget.fit,
                    memCacheWidth: cacheWidth,
                    memCacheHeight: cacheHeight,
                    maxWidthDiskCache: cacheWidth,
                    maxHeightDiskCache: cacheHeight,
                    fadeInDuration: const Duration(milliseconds: 120),
                    fadeOutDuration: Duration.zero,
                    placeholder: (_, _) => SizedBox(
                      width: widget.width,
                      height: widget.height,
                    ),
                    errorWidget: (_, _, _) {
                      _refreshUrl();
                      return fallback;
                    },
                  );
                },
              );
            },
          ),
        ],
      ),
    );
  }
}

class _ResolvedThumbnail extends StatefulWidget {
  const _ResolvedThumbnail({
    required this.reference,
    required this.width,
    required this.height,
    required this.fit,
    required this.urlResolver,
    required this.fallback,
  });

  final String reference;
  final double? width;
  final double? height;
  final BoxFit fit;
  final Future<String?> Function(String) urlResolver;
  final Widget fallback;

  @override
  State<_ResolvedThumbnail> createState() => _ResolvedThumbnailState();
}

class _ResolvedThumbnailState extends State<_ResolvedThumbnail> {
  late Future<String?> _resolved;

  @override
  void initState() {
    super.initState();
    _resolved = widget.urlResolver(widget.reference);
  }

  @override
  void didUpdateWidget(_ResolvedThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reference != widget.reference) {
      _resolved = widget.urlResolver(widget.reference);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<String?>(
        future: _resolved,
        builder: (context, snapshot) {
          final url = snapshot.data;
          if (snapshot.connectionState != ConnectionState.done || url == null) {
            return widget.fallback;
          }
          return CachedNetworkImage(
            imageUrl: url,
            cacheKey: widget.reference.trim(),
            width: widget.width,
            height: widget.height,
            fit: widget.fit,
            memCacheWidth: widget.width == null
                ? null
                : (widget.width! * MediaQuery.devicePixelRatioOf(context)).ceil(),
            fadeInDuration: const Duration(milliseconds: 80),
            fadeOutDuration: Duration.zero,
            placeholder: (_, _) => widget.fallback,
            errorWidget: (_, _, _) => widget.fallback,
          );
        },
      );
}

/// Prefetches an image into Flutter's memory cache and the persistent image
/// cache. Call this only for a small number of items expected to appear soon.
Future<void> prefetchAppImage(
  BuildContext context,
  String reference, {
  int? cacheWidth,
  int? cacheHeight,
}) async {
  final normalized = reference.trim();
  if (normalized.isEmpty) return;
  final url = await resolveMediaDownloadUrl(normalized);
  if (url == null || !context.mounted) return;
  await precacheImage(
    CachedNetworkImageProvider(
      url,
      cacheKey: normalized,
      maxWidth: cacheWidth,
      maxHeight: cacheHeight,
    ),
    context,
  );
}

/// Bytes-backed variant for avatars captured locally before upload.
class AppMemoryImageLoader extends StatelessWidget {
  const AppMemoryImageLoader({
    required this.bytes,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
    this.borderRadius,
    super.key,
  });

  final Uint8List? bytes;
  final double? width;
  final double? height;
  final BoxFit fit;
  final BorderRadius? borderRadius;

  @override
  Widget build(BuildContext context) {
    final data = bytes;
    if (data == null || data.isEmpty) {
      return SizedBox(width: width, height: height);
    }
    Widget image = Image.memory(
      data,
      width: width,
      height: height,
      fit: fit,
      gaplessPlayback: true,
      cacheWidth: width == null
          ? null
          : (width! * MediaQuery.devicePixelRatioOf(context)).ceil(),
    );
    if (borderRadius != null) {
      image = ClipRRect(borderRadius: borderRadius!, child: image);
    }
    return image;
  }
}
