import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:pubget/core/errors/failure.dart';
import 'package:pubget/core/errors/result.dart';
import 'package:pubget/core/l10n/app_strings.dart';
import 'package:pubget/core/widgets/pubget_design_system.dart';
import 'package:pubget/features/authentication/models/auth_user.dart';
import 'package:pubget/features/authentication/providers/auth_provider.dart';
import 'package:pubget/features/groups/models/group_models.dart';
import 'package:pubget/features/groups/providers/group_provider.dart';
import 'package:pubget/features/groups/repositories/group_repository.dart';
import 'package:pubget/features/groups/screens/group_invite_page.dart';

import 'authentication_test_support.dart';

/// §2.1 — accepting a private invite must never fail silently: a refused join
/// renders the honest failure surface with a retry, and a pending join marks
/// the primary button busy instead of letting the user double-submit.
class _FailingInviteRepository extends Fake implements GroupRepository {
  int joinCalls = 0;

  @override
  Future<Result<void>> joinGroup({
    required String groupId,
    String? inviteId,
    GroupJoinPayload? join,
  }) async {
    joinCalls++;
    return const FailureResult<void>(PermissionError('Invite revoked'));
  }
}

Future<AuthProvider> _signedInAuth() async {
  final repository = FakeAuthRepository(
    user: const AuthUser(id: 'alice', email: 'alice@example.com'),
  );
  final auth = AuthProvider(repository: repository);
  await auth.initialize();
  return auth;
}

void main() {
  testWidgets('invite join failure surfaces the honest failure state', (
    tester,
  ) async {
    final auth = await _signedInAuth();
    final repository = _FailingInviteRepository();
    final groups = GroupProvider(repository: repository);
    addTearDown(auth.dispose);
    addTearDown(groups.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>.value(value: auth),
          ChangeNotifierProvider<GroupProvider>.value(value: groups),
        ],
        child: const MaterialApp(
          home: GroupInvitePage(groupId: 'g1', inviteId: 'inv-1'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final copy = AppStrings.of(tester.element(find.byType(GroupInvitePage)));
    await tester.tap(find.text(copy.acceptInvitation));
    await tester.pumpAndSettle();

    expect(repository.joinCalls, 1);
    expect(find.byType(PubgetFailureStateView), findsOneWidget);
    expect(find.text(copy.inviteJoinFailed), findsOneWidget);
    expect(find.text(copy.tryAgain), findsOneWidget);
  });
}
