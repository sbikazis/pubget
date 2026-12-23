import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../app/app_back_button.dart';
import '../../../core/l10n/app_strings.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/pubget_design_system.dart';
import '../providers/group_members_provider.dart';

class JoinRequestsPage extends StatefulWidget {
  const JoinRequestsPage({required this.groupId, super.key});

  final String groupId;

  @override
  State<JoinRequestsPage> createState() => _JoinRequestsPageState();
}

class _JoinRequestsPageState extends State<JoinRequestsPage> {
  @override
  void initState() {
    super.initState();
    final provider = context.read<GroupMembersProvider>();
    Future<void>.microtask(() => provider.loadRequests(widget.groupId));
  }

  @override
  Widget build(BuildContext context) {
    final copy = AppStrings.of(context);
    final provider = context.watch<GroupMembersProvider>();
    return Scaffold(
      appBar: AppBar(
        leading: AppBackButton.maybeOf(context),
        title: Text(copy.joinRequests)),
      body: PubgetAtmosphere(
        child: PubgetLoadingStateView(
          state: provider.state,
          onRetry: () => provider.loadRequests(widget.groupId),
          empty: PubgetEmptyState(title: copy.noPendingRequests),
          error: PubgetErrorState(
            message: copy.requestsCouldNotLoad,
            failure: provider.failure,
            onRetry: () => provider.loadRequests(widget.groupId),
          ),
          offline: PubgetOfflineState(
            onRetry: () => provider.loadRequests(widget.groupId),
          ),
          child: ListView.separated(
            padding: const EdgeInsets.all(AppSpacing.lg),
            itemCount: provider.requests.length,
            separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.sm),
            itemBuilder: (context, index) {
              final request = provider.requests[index];
              return PubgetCard(
                child: Row(
                  children: <Widget>[
                    Expanded(child: Text(request.uid)),
                    PubgetIconButton(
                      icon: Icons.check,
                      tooltip: copy.acceptRequest,
                      onPressed: () =>
                          provider.decideRequest(request.uid, accept: true),
                    ),
                    PubgetIconButton(
                      icon: Icons.close,
                      tooltip: copy.rejectRequest,
                      onPressed: () =>
                          provider.decideRequest(request.uid, accept: false),
                    ),
                  ],
                ),
              );
            },
          ),
        )
      ),
    );
  }
}
