import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../app/app_back_button.dart';
import '../../../core/loading/loading_state.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/pubget_design_system.dart';
import '../../authentication/providers/auth_provider.dart';
import '../l10n/group_copy.dart';
import '../providers/group_provider.dart';
import '../providers/roleplay_provider.dart';

class RoleplayCharacterPage extends StatefulWidget {
  const RoleplayCharacterPage({required this.groupId, super.key});

  final String groupId;

  @override
  State<RoleplayCharacterPage> createState() => _RoleplayCharacterPageState();
}

class _RoleplayCharacterPageState extends State<RoleplayCharacterPage> {
  final TextEditingController _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    final provider = context.read<RoleplayProvider>();
    Future<void>.microtask(() {
      if (mounted) provider.load(widget.groupId);
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final copy = GroupCopy.of(context);
    final provider = context.watch<RoleplayProvider>();
    final membership = context.watch<GroupProvider>().membership;
    final currentCharacter = membership?.roleplayCharacter;
    final currentKey = currentCharacter?['key'] as String?;
    final currentName = currentCharacter?['name'] as String?;
    return Scaffold(
      appBar: AppBar(
        leading: AppBackButton.maybeOf(context),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(copy.roleplayCharacterTitle),
            if (currentName != null && currentName.trim().isNotEmpty)
              Text(
                currentName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall,
              ),
          ],
        ),
        actions: <Widget>[
          if (currentKey != null && currentKey.isNotEmpty)
            TextButton.icon(
              key: const Key('group-roleplay-release'),
              onPressed: provider.state == LoadingState.refreshing
                  ? null
                  : () async {
                      final result = await provider.release(
                        widget.groupId,
                        currentKey,
                      );
                      if (!context.mounted || !result.isSuccess) return;
                      final userId =
                          context.read<AuthProvider>().currentUser?.id;
                      if (userId != null) {
                        await context.read<GroupProvider>().load(
                          groupId: widget.groupId,
                          userId: userId,
                        );
                      }
                    },
              icon: const Icon(Icons.person_remove_alt_1),
              label: Text(copy.releaseCharacter),
            ),
        ],
      ),
      body: Column(
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.md,
              AppSpacing.lg,
              0,
            ),
            child: TextField(
              key: const Key('group-roleplay-character-search'),
              controller: _searchController,
              textInputAction: TextInputAction.search,
              onSubmitted: provider.searchCharacters,
              decoration: InputDecoration(
                hintText: copy.searchCharacters,
                prefixIcon: const Icon(Icons.search),
                suffixIcon: IconButton(
                  tooltip: copy.searchCharacters,
                  onPressed: () => provider.searchCharacters(_searchController.text),
                  icon: const Icon(Icons.arrow_forward),
                ),
              ),
            ),
          ),
          Expanded(
            child: PubgetLoadingStateView(
        state: provider.state,
        onRetry: () => provider.load(widget.groupId),
        empty: PubgetEmptyState(
          key: const Key('group-roleplay-empty'),
          title: copy.roleplayNoCharacters,
          message: copy.roleplayAllReserved,
          icon: Icons.person_off_outlined,
        ),
        error: PubgetErrorState(
          key: const Key('group-roleplay-error'),
          message: copy.roleplayCharactersLoadFailed,
          failure: provider.failure,
          onRetry: () => provider.load(widget.groupId),
        ),
        offline: PubgetOfflineState(
          onRetry: () => provider.load(widget.groupId),
        ),
        child: GridView.builder(
          padding: const EdgeInsets.all(AppSpacing.lg),
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 260,
            mainAxisSpacing: AppSpacing.md,
            crossAxisSpacing: AppSpacing.md,
          ),
          itemCount: provider.characters.length,
          itemBuilder: (context, index) {
            final character = provider.characters[index];
            return PubgetCard(
              key: Key('group-roleplay-character-${character.key}'),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  PubgetAvatar(
                    // The catalog's own portrait for this character. Falling
                    // back to the initial here hid every character image.
                    imageUrl: character.avatarUrl.isEmpty
                        ? null
                        : character.avatarUrl,
                    name: character.name,
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Text(character.name),
                  const SizedBox(height: AppSpacing.md),
                  PubgetPrimaryButton(
                    key: Key('group-roleplay-reserve-${character.key}'),
                    onPressed: provider.state == LoadingState.refreshing
                        ? null
                        : () async {
                            final result = await provider.reserve(
                              widget.groupId,
                              character,
                            );
                            if (!context.mounted || !result.isSuccess) return;
                            final userId =
                                context.read<AuthProvider>().currentUser?.id;
                            if (userId != null) {
                              await context.read<GroupProvider>().load(
                                groupId: widget.groupId,
                                userId: userId,
                              );
                            }
                          },
                    semanticLabel: '${copy.reserveCharacter} ${character.name}',
                    child: Text(copy.reserveCharacter),
                  ),
                ],
              ),
            );
          },
        ),
          ),
        ],
      ),
    );
  }
}