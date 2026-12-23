import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../app/app_back_button.dart';
import '../../../core/loading/loading_state.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/pubget_design_system.dart';
import '../../authentication/providers/auth_provider.dart';
import '../l10n/group_copy.dart';
import '../models/group_models.dart';
import '../providers/group_provider.dart';
import '../repositories/group_repository.dart';

class GroupSettingsPage extends StatefulWidget {
  const GroupSettingsPage({required this.groupId, super.key});

  final String groupId;

  @override
  State<GroupSettingsPage> createState() => _GroupSettingsPageState();
}

class _GroupSettingsPageState extends State<GroupSettingsPage> {
  final _name = TextEditingController();
  final _description = TextEditingController();
  final _rules = TextEditingController();
  JoinPolicy _joinPolicy = JoinPolicy.open;
  bool _isSearchable = true;
  var _hydratedGroupId = '';
  var _requestedLoad = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_requestedLoad) return;
    final userId = context.read<AuthProvider>().currentUser?.id;
    if (userId == null) return;
    _requestedLoad = true;
    final provider = context.read<GroupProvider>();
    Future<void>.microtask(
      () => provider.load(groupId: widget.groupId, userId: userId),
    );
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    _rules.dispose();
    super.dispose();
  }

  void _hydrate(Group group) {
    if (_hydratedGroupId == group.id) return;
    _hydratedGroupId = group.id;
    _name.text = group.name;
    _description.text = group.description;
    _rules.text = group.rules;
    _joinPolicy = group.joinPolicy;
    _isSearchable = group.isSearchable;
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<GroupProvider>();
    final copy = GroupCopy.of(context);
    final group = provider.group;
    if (group != null && group.id == widget.groupId) {
      _hydrate(group);
    }
    final allowed = provider.canManageSettings && group?.id == widget.groupId;
    return Scaffold(
      appBar: AppBar(
        leading: AppBackButton.maybeOf(context),
        title: Text(copy.settingsTitle)),
      body: PubgetAtmosphere(
        child: PubgetLoadingStateView(
          state: provider.state,
          onRetry: () => _reload(context),
          empty: PubgetEmptyState(title: copy.settingsUnavailable),
          error: PubgetErrorState(
            message: copy.settingsLoadFailed,
            failure: provider.failure,
            onRetry: () => _reload(context),
          ),
          offline: PubgetOfflineState(onRetry: () => _reload(context)),
          child: !allowed
              ? PubgetEmptyState(
                  title: copy.settingsNotAllowed,
                  message: copy.settingsNotAllowedMessage,
                  icon: Icons.lock_outline,
                )
              : ListView(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  children: <Widget>[
                    PubgetTextField(
                      key: const Key('group-settings-name'),
                      controller: _name,
                      label: copy.name,
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    PubgetTextArea(
                      key: const Key('group-settings-description'),
                      controller: _description,
                      label: copy.description,
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    PubgetTextArea(
                      key: const Key('group-settings-rules'),
                      controller: _rules,
                      label: copy.rules,
                      minLines: 5,
                    ),
                    const SizedBox(height: AppSpacing.md),
                    DropdownButtonFormField<JoinPolicy>(
                      key: const Key('group-settings-join-policy'),
                      value: _joinPolicy,
                      items: JoinPolicy.values
                          .map(
                            (policy) => DropdownMenuItem(
                              value: policy,
                              child: Text(groupJoinPolicyLabel(policy)),
                            ),
                          )
                          .toList(growable: false),
                      onChanged: (value) {
                        if (value == null) return;
                        setState(() => _joinPolicy = value);
                      },
                      decoration: InputDecoration(labelText: copy.joinPolicy),
                    ),
                    SwitchListTile(
                      key: const Key('group-settings-searchable'),
                      value: _isSearchable,
                      onChanged: (value) => setState(() => _isSearchable = value),
                      title: Text(copy.showInSearchToggle),
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    PubgetPrimaryButton(
                      key: const Key('group-settings-save'),
                      onPressed: provider.state == LoadingState.refreshing
                          ? null
                          : () => _save(provider),
                      semanticLabel: copy.saveSettingsSemantic,
                      loading: provider.state == LoadingState.refreshing,
                      child: Text(copy.saveSettings),
                    ),
                  ],
                ),
        )
      ),
    );
  }

  Future<void> _reload(BuildContext context) async {
    final userId = context.read<AuthProvider>().currentUser?.id;
    if (userId == null) return;
    await context.read<GroupProvider>().load(
      groupId: widget.groupId,
      userId: userId,
    );
  }

  Future<void> _save(GroupProvider provider) async {
    await provider.updateSettings(
      groupId: widget.groupId,
      settings: GroupSettingsUpdate(
        name: _name.text,
        description: _description.text,
        rules: _rules.text,
        joinPolicy: _joinPolicy,
        isSearchable: _isSearchable,
      ),
    );
  }
}
