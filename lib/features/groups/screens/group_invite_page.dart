import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../app/app_back_button.dart';
import '../../../app/app_router.dart';
import '../../../core/l10n/app_strings.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/pubget_design_system.dart';
import '../../authentication/providers/auth_provider.dart';
import '../providers/group_provider.dart';

class GroupInvitePage extends StatelessWidget {
  const GroupInvitePage({
    required this.groupId,
    required this.inviteId,
    super.key,
  });

  final String groupId;
  final String inviteId;

  @override
  Widget build(BuildContext context) {
    final copy = AppStrings.of(context);
    final provider = context.watch<GroupProvider>();
    return Scaffold(
      appBar: AppBar(
        leading: AppBackButton.maybeOf(context),
        title: Text(copy.groupInvitation)),
      body: PubgetAtmosphere(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.xl),
            child: PubgetCard(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const Icon(Icons.group_add_outlined, size: 48),
                  const SizedBox(height: AppSpacing.md),
                  Text(
                    copy.groupInvitationMessage,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  PubgetPrimaryButton(
                    onPressed: () async {
                      final userId =
                          context.read<AuthProvider>().currentUser?.id;
                      if (userId == null) return;
                      final result = await provider.join(
                        groupId,
                        userId: userId,
                        inviteId: inviteId,
                      );
                      if (context.mounted && result.isSuccess) {
                        await AppNavigation.go(
                          context,
                          '/group-chat?groupId=$groupId',
                        );
                      }
                    },
                    semanticLabel: copy.acceptGroupInvitation,
                    child: Text(copy.acceptInvitation),
                  ),
                ],
              ),
            ),
          ),
        )
      ),
    );
  }
}
