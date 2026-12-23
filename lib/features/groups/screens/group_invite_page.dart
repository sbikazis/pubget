import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../app/app_back_button.dart';
import '../../../app/app_router.dart';
import '../../../core/l10n/app_strings.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/pubget_design_system.dart';
import '../../authentication/providers/auth_provider.dart';
import '../providers/group_provider.dart';

/// Landing surface for a private group invitation link.
///
/// Mirrors the canonical state contract (§2.1): a refused or broken join
/// renders the honest failure surface with a retry, an in-flight join shows a
/// busy primary button, and only a successful join navigates into the chat.
class GroupInvitePage extends StatefulWidget {
  const GroupInvitePage({
    required this.groupId,
    required this.inviteId,
    super.key,
  });

  final String groupId;
  final String inviteId;

  @override
  State<GroupInvitePage> createState() => _GroupInvitePageState();
}

class _GroupInvitePageState extends State<GroupInvitePage> {
  bool _joining = false;
  bool _failed = false;

  Future<void> _accept() async {
    if (_joining) return;
    final userId = context.read<AuthProvider>().currentUser?.id;
    if (userId == null) return;
    setState(() {
      _joining = true;
      _failed = false;
    });
    final result = await context.read<GroupProvider>().join(
      widget.groupId,
      userId: userId,
      inviteId: widget.inviteId,
    );
    if (!mounted) return;
    setState(() {
      _joining = false;
      _failed = !result.isSuccess;
    });
    if (result.isSuccess) {
      await AppNavigation.go(
        context,
        '/group-chat?groupId=${widget.groupId}',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final copy = AppStrings.of(context);
    return Scaffold(
      appBar: AppBar(
        leading: AppBackButton.maybeOf(context),
        title: Text(copy.groupInvitation),
      ),
      body: PubgetAtmosphere(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.xl),
            child: _failed
                ? PubgetFailureStateView(
                    title: copy.groupInvitation,
                    message: copy.inviteJoinFailed,
                    retryLabel: copy.tryAgain,
                    onRetry: _accept,
                  )
                : PubgetCard(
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
                          onPressed: _joining ? null : _accept,
                          loading: _joining,
                          semanticLabel: copy.acceptGroupInvitation,
                          child: Text(copy.acceptInvitation),
                        ),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
