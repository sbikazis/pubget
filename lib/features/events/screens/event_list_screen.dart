import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../app/app_back_button.dart';
import '../../../app/app_router.dart';
import '../../../core/l10n/app_strings.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/pubget_design_system.dart';
import '../../authentication/providers/auth_provider.dart';
import '../../groups/providers/group_provider.dart';
import '../models/event_models.dart';
import '../providers/event_providers.dart';
import '../widgets/event_widgets.dart';

class EventListScreen extends StatefulWidget {
  const EventListScreen({this.groupId, super.key});

  final String? groupId;

  @override
  State<EventListScreen> createState() => _EventListScreenState();
}

class _EventListScreenState extends State<EventListScreen> {
  String _query = '';
  EventType? _typeFilter;

  List<PubgetEvent> _filter(List<PubgetEvent> events) {
    final query = _query.trim().toLowerCase();
    return events
        .where((event) {
          final matchesQuery =
              query.isEmpty ||
              event.title.toLowerCase().contains(query) ||
              event.description.toLowerCase().contains(query);
          final matchesType = _typeFilter == null || event.type == _typeFilter;
          return matchesQuery && matchesType;
        })
        .toList(growable: false);
  }

  @override
  void initState() {
    super.initState();
    final list = context.read<EventListProvider>();
    final uid = context.read<AuthProvider>().currentUser?.id;
    Future<void>.microtask(() async {
      if (widget.groupId != null) {
        await list.loadGroup(widget.groupId!);
      } else {
        await list.loadHome();
      }
      if (uid != null) await list.loadMine(uid);
    });
  }

  @override
  Widget build(BuildContext context) {
    final list = context.watch<EventListProvider>();
    final copy = AppStrings.of(context);
    final groupId = widget.groupId;
    return DefaultTabController(
      length: groupId == null ? 4 : 1,
      child: Scaffold(
        appBar: AppBar(
          leading: AppBackButton.maybeOf(context),
          title: Text(
            groupId == null ? copy.eventListTitle : copy.eventGroupEventsTitle,
          ),
          bottom: groupId == null
              ? TabBar(
                  isScrollable: true,
                  tabs: <Widget>[
                    Tab(text: copy.eventTabActive),
                    Tab(text: copy.eventTabUpcoming),
                    Tab(text: copy.eventTabRecent),
                    Tab(text: copy.eventTabMine),
                  ],
                )
              : null,
        ),
        floatingActionButton:
            groupId == null ||
                context.watch<GroupProvider>().canCreateEvents != true
            ? null
            : FloatingActionButton.extended(
                onPressed: () => AppNavigation.go(
                  context,
                  '/events/create?groupId=${Uri.encodeComponent(groupId)}',
                ),
                label: Text(copy.eventCreate),
                icon: const Icon(Icons.add),
              ),
        body: PubgetAtmosphere(
          child: PubgetLoadingStateView(
            state: list.state,
            onRetry: () => widget.groupId == null
                ? list.loadHome()
                : list.loadGroup(widget.groupId!),
            empty: PubgetEmptyState(
              title: copy.eventNoActiveYet,
              message: copy.eventNoActiveMessage,
              icon: Icons.celebration_outlined,
              action:
                  groupId != null &&
                      context.watch<GroupProvider>().canCreateEvents == true
                  ? PubgetPrimaryButton(
                      onPressed: () => AppNavigation.go(
                        context,
                        '/events/create?groupId=${Uri.encodeComponent(groupId)}',
                      ),
                      semanticLabel: copy.eventCreate,
                      child: Text(copy.eventCreate),
                    )
                  : null,
            ),
            error: PubgetErrorState(
              message: copy.eventLoadFailed,
              failure: list.failure,
              onRetry: () => widget.groupId == null
                  ? list.loadHome()
                  : list.loadGroup(widget.groupId!),
            ),
            offline: PubgetOfflineState(
              onRetry: () => widget.groupId == null
                  ? list.loadHome()
                  : list.loadGroup(widget.groupId!),
            ),
            child: Column(
              children: <Widget>[
                if (groupId == null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.md,
                      AppSpacing.sm,
                      AppSpacing.md,
                      0,
                    ),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: TextField(
                            decoration: InputDecoration(
                              hintText: copy.eventSearchHint,
                              prefixIcon: const Icon(Icons.search),
                            ),
                            onChanged: (value) => setState(() => _query = value),
                          ),
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        DropdownButton<EventType?>(
                          value: _typeFilter,
                          hint: Text(copy.eventFilterType),
                          items: <DropdownMenuItem<EventType?>>[
                            DropdownMenuItem<EventType?>(
                              value: null,
                              child: Text(copy.eventFilterAll),
                            ),
                            ...EventType.values.map(
                              (type) => DropdownMenuItem<EventType?>(
                                value: type,
                                child: Text(
                                  AppStrings.of(
                                    context,
                                  ).eventTypeLabel(type.name),
                                ),
                              ),
                            ),
                          ],
                          onChanged: (value) =>
                              setState(() => _typeFilter = value),
                        ),
                      ],
                    ),
                  ),
                Expanded(
                  child: groupId == null
                      ? TabBarView(
                          children: <Widget>[
                            _EventTiles(
                              events: _filter(list.active),
                              onLoadMore: list.loadMoreActive,
                              loadingMore: list.loadingMore,
                              hasMore: list.hasMoreActive,
                            ),
                            _EventTiles(events: _filter(list.upcoming)),
                            _EventTiles(events: _filter(list.recent)),
                            _EventTiles(events: _filter(list.mine)),
                          ],
                        )
                      : _EventTiles(events: _filter(list.groupEvents)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _EventTiles extends StatelessWidget {
  const _EventTiles({
    required this.events,
    this.onLoadMore,
    this.loadingMore = false,
    this.hasMore = true,
  });

  final List<PubgetEvent> events;
  final Future<void> Function()? onLoadMore;
  final bool loadingMore;
  final bool hasMore;

  @override
  Widget build(BuildContext context) {
    final copy = AppStrings.of(context);
    if (events.isEmpty && !loadingMore) {
      return PubgetEmptyState(
        title: copy.eventNoActiveYet,
        message: copy.eventNoActiveMessage,
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(AppSpacing.md),
      itemCount: events.length + (onLoadMore == null || !hasMore ? 0 : 1),
      separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.sm),
      itemBuilder: (context, index) {
        if (index >= events.length) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
            child: Center(
              child: loadingMore
                  ? const CircularProgressIndicator()
                  : OutlinedButton(
                      onPressed: onLoadMore,
                      child: Text(copy.loadMore),
                    ),
            ),
          );
        }
        final event = events[index];
        return PubgetCard(
          key: ValueKey<String>('event-${event.id}'),
          onTap: () => EventLinks.open(context, event.id),
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(event.title),
            subtitle: Text(
              '${copy.eventTypeLabel(event.type.name)} · '
              '${copy.eventStatusLabel(event.status.name)}',
            ),
            trailing: EventCountdown(event: event),
          ),
        );
      },
    );
  }
}
