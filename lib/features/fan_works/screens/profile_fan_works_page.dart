import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../app/app_back_button.dart';
import '../../../core/errors/failure.dart';
import '../../../core/loading/loading_state.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/pubget_design_system.dart';
import '../../authentication/providers/auth_provider.dart';
import '../l10n/fan_work_copy.dart';
import '../models/fan_work_models.dart';
import '../providers/fan_work_providers.dart';
import '../repositories/fan_work_repository.dart';
import '../widgets/fan_work_widgets.dart';

/// Full list of one creator's published Fan Works, opened from the profile.
class ProfileFanWorksPage extends StatefulWidget {
  const ProfileFanWorksPage({this.userId, super.key});

  final String? userId;

  @override
  State<ProfileFanWorksPage> createState() => _ProfileFanWorksPageState();
}

class _ProfileFanWorksPageState extends State<ProfileFanWorksPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  final _scroll = ScrollController();
  final _items = <FanWork>[];
  FanWork? _cursor;
  var _hasMore = true;
  var _loading = false;
  var _loaded = false;
  Failure? _failure;
  FanWorkAnalyticsProvider? _analyticsProvider;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _scroll.addListener(_maybeLoadMore);
    final repository = context.read<FanWorkRepository>();
    final uid = widget.userId ?? '';
    Future<void>.microtask(() {
      _loadMore();
      if (uid.isNotEmpty) {
        _analyticsProvider = FanWorkAnalyticsProvider(repository: repository);
        _analyticsProvider!.load(uid);
      }
    });
  }

  @override
  void dispose() {
    _scroll.removeListener(_maybeLoadMore);
    _scroll.dispose();
    _tabController.dispose();
    _analyticsProvider?.dispose();
    super.dispose();
  }

  Future<void> _loadMore() async {
    if (_loading || !_hasMore || _failure != null) return;
    final uid = widget.userId ?? '';
    if (uid.isEmpty) return;
    FanWorkRepository repository;
    try {
      repository = context.read<FanWorkRepository>();
    } on ProviderNotFoundException {
      setState(() {
        _loaded = true;
        _hasMore = false;
      });
      return;
    }
    setState(() {
      _loading = true;
      _failure = null;
    });
    final result = await repository.getCreatorWorks(
      creatorId: uid,
      after: _cursor,
      limit: 12,
    );
    if (!mounted) return;
    setState(() {
      _loading = false;
      _loaded = true;
      final failure = result.failureOrNull;
      if (failure != null) {
        _failure = failure;
        return;
      }
      final page = result.valueOrNull;
      if (page != null) {
        _items.addAll(page.items);
        _cursor = page.cursor;
        _hasMore = page.hasMore;
      }
    });
  }

  void _maybeLoadMore() {
    if (!_scroll.hasClients) return;
    if (_scroll.position.extentAfter < 400) unawaited(_loadMore());
  }

  void _retry() {
    setState(() {
      _failure = null;
      _loaded = false;
    });
    unawaited(_loadMore());
  }

  @override
  Widget build(BuildContext context) {
    final currentUserId = context.read<AuthProvider>().currentUser?.id;
    final isOwner = currentUserId != null && currentUserId == widget.userId;
    final copy = FanWorkCopy.of(context);
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        leading: AppBackButton.maybeOf(context),
        title: Text(copy.feedTitle),
        bottom: TabBar(
          controller: _tabController,
          tabs: [
            Tab(text: copy.works),
            if (isOwner) Tab(text: copy.analytics),
          ],
        ),
      ),
      body: PubgetAtmosphere(
        child: TabBarView(
          controller: _tabController,
          children: [
            SafeArea(
              child: Builder(
                builder: (context) {
                  if (_failure != null) {
                    return PubgetFailureStateView(
                      failure: _failure,
                      message: copy.couldNotLoadFanWorks,
                      onRetry: () async {
                        _retry();
                      },
                    );
                  }
                  if (!_loaded && _items.isEmpty) {
                    return const PubgetPageLoading();
                  }
                  if (_loaded && _items.isEmpty) {
                    return PubgetEmptyState(
                      icon: Icons.brush_outlined,
                      title: isOwner
                          ? copy.noFanWorksOwner
                          : copy.noFanWorksVisitor,
                      message: isOwner
                          ? copy.shareAWorkHint
                          : copy.creatorNoWorksHint,
                    );
                  }
                  return GridView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.all(AppSpacing.sm),
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 2,
                      mainAxisSpacing: AppSpacing.sm,
                      crossAxisSpacing: AppSpacing.sm,
                      childAspectRatio: 0.62,
                    ),
                    itemCount: _items.length + (_hasMore ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (index >= _items.length) {
                        return const PubgetPageLoading();
                      }
                      return FanWorkPreviewCard(work: _items[index]);
                    },
                  );
                },
              ),
            ),
            if (isOwner && _analyticsProvider != null)
              _FanWorkAnalyticsDashboard(provider: _analyticsProvider!)
            else if (isOwner)
              const PubgetPageLoading()
            else
              Center(child: Text(copy.analyticsOwnOnly)),
          ],
        )
      ),
    );
  }
}

class _FanWorkAnalyticsDashboard extends StatelessWidget {
  const _FanWorkAnalyticsDashboard({required this.provider});

  final FanWorkAnalyticsProvider provider;

  @override
  Widget build(BuildContext context) {
    return Consumer<FanWorkAnalyticsProvider>(
      builder: (context, provider, _) {
        if (provider.state == LoadingState.loading) {
          return const PubgetPageLoading();
        }
        if (provider.state == LoadingState.error) {
          return PubgetFailureStateView(
            failure: provider.failure,
            onRetry: () async {
              await provider.load(provider.creatorId ?? '');
            },
          );
        }
        if (provider.state == LoadingState.offline) {
          return PubgetFailureStateView(
            failure: provider.failure,
            offlineHint: true,
            onRetry: () async {
              await provider.load(provider.creatorId ?? '');
            },
          );
        }
        final analytics = provider.analytics;
        if (analytics == null) {
          return const PubgetPageLoading();
        }
        return SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _StatsGrid(analytics: analytics),
              const SizedBox(height: AppSpacing.lg),
              _WorksByTypeChart(analytics: analytics),
              const SizedBox(height: AppSpacing.lg),
              _TopWorksSection(analytics: analytics),
            ],
          ),
        );
      },
    );
  }
}

class _StatsGrid extends StatelessWidget {
  const _StatsGrid({required this.analytics});

  final FanWorkAnalytics analytics;

  @override
  Widget build(BuildContext context) {
    final copy = FanWorkCopy.of(context);
    return GridView.count(
      crossAxisCount: 2,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: AppSpacing.md,
      crossAxisSpacing: AppSpacing.md,
      childAspectRatio: 1.5,
      children: [
        _StatCard(
          label: copy.totalWorks,
          value: '${analytics.totalWorks}',
          icon: Icons.auto_awesome,
        ),
        _StatCard(
          label: copy.publishedLabel,
          value: '${analytics.publishedWorks}',
          icon: Icons.publish,
        ),
        _StatCard(
          label: copy.draftsLabel,
          value: '${analytics.draftWorks}',
          icon: Icons.drafts,
        ),
        _StatCard(
          label: copy.totalLikes,
          value: '${analytics.totalLikes}',
          icon: Icons.favorite,
        ),
        _StatCard(
          label: copy.totalSaves,
          value: '${analytics.totalBookmarks}',
          icon: Icons.bookmark,
        ),
        _StatCard(
          label: copy.totalComments,
          value: '${analytics.totalComments}',
          icon: Icons.comment,
        ),
        _StatCard(
          label: copy.avgRating,
          value: analytics.averageRating.toStringAsFixed(1),
          icon: Icons.star,
        ),
        _StatCard(
          label: copy.totalRatings,
          value: '${analytics.totalRatings}',
          icon: Icons.star_border,
        ),
      ],
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.label,
    required this.value,
    required this.icon,
  });

  final String label;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return PubgetCard(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 32, color: Theme.of(context).colorScheme.primary),
          const SizedBox(height: 8),
          Text(value, style: Theme.of(context).textTheme.headlineMedium),
          Text(label, style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
  }
}

class _WorksByTypeChart extends StatelessWidget {
  const _WorksByTypeChart({required this.analytics});

  final FanWorkAnalytics analytics;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final copy = FanWorkCopy.of(context);
    final rows = analytics.worksByType.entries
        .map((entry) {
          final total = analytics.totalWorks;
          final percentage = total > 0 ? entry.value / total : 0.0;
          final type = FanWorkType.values
              .where((t) => t.name == entry.key)
              .firstOrNull;
          final label = type == null ? entry.key : copy.typeLabel(type);
          final caption =
              '${entry.value} (${(percentage * 100).toStringAsFixed(0)}%)';
          return Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(label, style: theme.textTheme.bodyMedium),
                    Text(caption, style: theme.textTheme.bodySmall),
                  ],
                ),
                const SizedBox(height: 4),
                LinearProgressIndicator(
                  value: percentage,
                  backgroundColor: theme.colorScheme.surfaceContainerHighest,
                  valueColor: AlwaysStoppedAnimation<Color>(
                    theme.colorScheme.primary,
                  ),
                  minHeight: 6,
                  borderRadius: BorderRadius.circular(3),
                ),
              ],
            ),
          );
        })
        .toList(growable: false);
    return PubgetCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(copy.worksByType, style: theme.textTheme.titleMedium),
          const SizedBox(height: AppSpacing.md),
          ...rows,
        ],
      ),
    );
  }
}

class _TopWorksSection extends StatelessWidget {
  const _TopWorksSection({required this.analytics});

  final FanWorkAnalytics analytics;

  @override
  Widget build(BuildContext context) {
    if (analytics.topWorks.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final copy = FanWorkCopy.of(context);
    return PubgetCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(copy.topWorks, style: theme.textTheme.titleMedium),
          const SizedBox(height: AppSpacing.md),
          ...analytics.topWorks.map(
            (work) => ListTile(
              contentPadding: EdgeInsets.zero,
              leading: work.coverPath.isNotEmpty
                  ? SizedBox(
                      width: 48,
                      height: 64,
                      child: AppImageLoader(
                        imageUrl: work.coverPath,
                        fit: BoxFit.cover,
                      ),
                    )
                  : const Icon(Icons.auto_awesome_outlined, size: 40),
              title: Text(
                work.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '${copy.typeLabel(work.type)} · ${work.creatorName}',
              ),
              onTap: () => FanWorkLinks.open(context, work.id),
            ),
          ),
        ],
      ),
    );
  }
}
