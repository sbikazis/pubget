import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../app/app_back_button.dart';
import '../../authentication/providers/auth_provider.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/pubget_design_system.dart';
import '../providers/group_members_provider.dart';
import '../providers/group_provider.dart';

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

  Future<void> _decide(String uid, {required bool accept}) async {
    final result = await context.read<GroupMembersProvider>().decideRequest(
      uid,
      accept: accept,
    );
    if (!mounted || !result.isSuccess) return;
    final userId = context.read<AuthProvider>().currentUser?.id;
    if (userId == null) return;
    await context.read<GroupProvider>().load(
      groupId: widget.groupId,
      userId: userId,
    );
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<GroupMembersProvider>();
    return Scaffold(
      appBar: AppBar(
        leading: AppBackButton.maybeOf(context),
        title: const Text('Join requests')),
      body: PubgetLoadingStateView(
        state: provider.state,
        onRetry: () => provider.loadRequests(widget.groupId),
        empty: const PubgetEmptyState(title: 'No pending requests'),
        error: PubgetErrorState(
          message: 'Requests could not load.',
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
                    tooltip: 'Accept request',
                    onPressed: () => _decide(request.uid, accept: true),
                  ),
                  PubgetIconButton(
                    icon: Icons.close,
                    tooltip: 'Reject request',
                    onPressed: () => _decide(request.uid, accept: false),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
