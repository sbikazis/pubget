import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/l10n/app_strings.dart';
import '../core/theme/app_colors.dart';
import '../features/reels/screens/reels_feed_page.dart';
import '../features/groups/screens/groups_home_page.dart';
import '../features/groups/screens/joined_groups_page.dart';
import '../features/home/screens/home_page.dart';
import '../features/notifications/providers/unread_engine.dart';
import '../features/notifications/widgets/unread_badge.dart';
import '../features/private_chat/screens/private_chats_list_screen.dart';
import 'app_route.dart';
import 'app_router.dart';
import 'app_shell_drawer.dart';
import 'app_shell_scope.dart';
import 'app_shell_tab.dart';

/// Persistent shell.
///
/// Master Spec §4.2 fixes the bottom bar as five destinations:
/// Discover · Groups · Joined · Private · Edits, with **no centre create
/// button**. Creation lives in the drawer (§4.3) instead of occupying a slot.
class AppShell extends StatefulWidget {
  const AppShell({super.key, this.pages});

  /// Production pages when null. Tests may inject five lightweight children.
  /// The order must match [AppShellTab].
  final List<Widget>? pages;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  AppRouterDelegate? _delegate;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final delegate = Router.of(context).routerDelegate;
    if (delegate is! AppRouterDelegate || identical(delegate, _delegate)) {
      return;
    }
    _delegate?.removeListener(_onRouteChanged);
    _delegate = delegate;
    _delegate!.addListener(_onRouteChanged);
  }

  void _onRouteChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _delegate?.removeListener(_onRouteChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final path = switch (Router.of(context).routerDelegate) {
      final AppRouterDelegate delegate =>
        switch (delegate.currentConfiguration) {
          ParameterizedRoute(:final path) => path,
          FoundationRoute() => AppShellTab.discover.path,
        },
      _ => AppShellTab.discover.path,
    };
    final tab = AppShellTabX.fromPath(path);
    final unread = context.watch<UnreadEngine>();
    final copy = AppStrings.of(context);
    final pages =
        widget.pages ??
        const <Widget>[
          HomePage(),
          GroupsHomePage(),
          JoinedGroupsPage(),
          PrivateChatsListScreen(),
          ReelsFeedPage(),
        ];

    return AppShellScope(
      openDrawer: () => _scaffoldKey.currentState?.openDrawer(),
      currentTab: tab,
      child: Scaffold(
        key: _scaffoldKey,
        drawer: const AppShellDrawer(),
        body: IndexedStack(index: tab.index, children: pages),
        bottomNavigationBar: SafeArea(
          top: false,
          child: NavigationBarTheme(
            data: NavigationBarThemeData(
              iconTheme: WidgetStateProperty.resolveWith<IconThemeData?>(
                (states) => IconThemeData(
                  color: states.contains(WidgetState.selected)
                      ? AppColors.gold
                      : Theme.of(context)
                          .colorScheme
                          .onSurface
                          .withValues(alpha: 0.7),
                  size: 24,
                ),
              ),
              labelTextStyle: WidgetStateProperty.resolveWith<TextStyle?>(
                (states) => Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: states.contains(WidgetState.selected)
                      ? AppColors.gold
                      : Theme.of(context)
                          .colorScheme
                          .onSurface
                          .withValues(alpha: 0.7),
                  fontWeight: states.contains(WidgetState.selected)
                      ? FontWeight.w800
                      : FontWeight.w500,
                ),
              ),
            ),
            child: NavigationBar(
              height: 80,
              elevation: 0,
              backgroundColor: Theme.of(context).colorScheme.surface,
              indicatorColor: AppColors.gold.withValues(alpha: 0.16),
              selectedIndex: tab.index,
              labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
              onDestinationSelected: (index) =>
                  _go(AppShellTab.values[index]),
              destinations: <Widget>[
                _destination(
                  tabKey: const Key('shell-tab-discover'),
                  icon: Icons.explore_outlined,
                  selectedIcon: Icons.explore,
                  label: copy.tabDiscover,
                ),
                _destination(
                  tabKey: const Key('shell-tab-groups'),
                  icon: Icons.groups_outlined,
                  selectedIcon: Icons.groups,
                  label: copy.tabGroups,
                  badge: unread.myGroups,
                ),
                _destination(
                  tabKey: const Key('shell-tab-joined'),
                  icon: Icons.group_outlined,
                  selectedIcon: Icons.group,
                  label: copy.tabJoined,
                  badge: unread.joinedGroups,
                ),
                _destination(
                  tabKey: const Key('shell-tab-private'),
                  icon: Icons.forum_outlined,
                  selectedIcon: Icons.forum,
                  label: copy.tabPrivate,
                  badge: unread.privateChats,
                ),
                _destination(
                  tabKey: const Key('shell-tab-edits'),
                  icon: Icons.movie_filter_outlined,
                  selectedIcon: Icons.movie_filter,
                  label: copy.tabEdits,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _go(AppShellTab next) {
    if (next == tab) return;
    AppNavigation.go(context, next.path);
  }

  NavigationDestination _destination({
    required Key tabKey,
    required IconData icon,
    required IconData selectedIcon,
    required String label,
    int badge = 0,
  }) {
    return NavigationDestination(
      key: tabKey,
      icon: UnreadBadge(count: badge, child: Icon(icon)),
      selectedIcon: UnreadBadge(count: badge, child: Icon(selectedIcon)),
      label: label,
    );
  }
}
