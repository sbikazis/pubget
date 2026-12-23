import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../app/app_back_button.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/pubget_design_system.dart';
import '../l10n/group_copy.dart';
import '../providers/roleplay_provider.dart';

class RoleplayCharacterPage extends StatefulWidget {
  const RoleplayCharacterPage({required this.groupId, super.key});

  final String groupId;

  @override
  State<RoleplayCharacterPage> createState() => _RoleplayCharacterPageState();
}

class _RoleplayCharacterPageState extends State<RoleplayCharacterPage> {
  final TextEditingController _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    final provider = context.read<RoleplayProvider>();
    Future<void>.microtask(() => provider.load(widget.groupId));
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final copy = GroupCopy.of(context);
    final provider = context.watch<RoleplayProvider>();
    final currentCharacter = provider.currentCharacter;
    return Scaffold(
      appBar: AppBar(
        leading: AppBackButton.maybeOf(context),
        title: Text(copy.roleplayCharacterTitle),
      ),
      body: PubgetAtmosphere(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              PubgetSearchField(
                key: const Key('roleplay-character-search'),
                controller: _search,
                hint: copy.searchCharacters,
                onChanged: provider.searchCharacters,
                onClear: () {
                  _search.clear();
                  provider.searchCharacters('');
                },
              ),
              if (currentCharacter != null) ...<Widget>[
                const SizedBox(height: AppSpacing.md),
                PubgetCard(
                  key: const Key('roleplay-current-character'),
                  child: Row(
                    children: <Widget>[
                      PubgetAvatar(
                        imageUrl: currentCharacter.avatarUrl.isEmpty
                            ? null
                            : currentCharacter.avatarUrl,
                        name: currentCharacter.name,
                      ),
                      const SizedBox(width: AppSpacing.md),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              copy.currentCharacter,
                              style: Theme.of(context).textTheme.labelSmall,
                            ),
                            Text(
                              currentCharacter.name,
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        key: const Key('roleplay-release-character'),
                        onPressed: provider.isMutating
                            ? null
                            : () => provider.release(widget.groupId),
                        child: Text(copy.releaseCharacter),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.md),
              Expanded(
                child: PubgetLoadingStateView(
                  state: provider.state,
                  onRetry: () => provider.refresh(),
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
                    onRetry: () => provider.refresh(),
                  ),
                  offline: PubgetOfflineState(
                    onRetry: () => provider.refresh(),
                  ),
                  child: GridView.builder(
                    key: const Key('roleplay-character-roster'),
                    padding: const EdgeInsets.only(bottom: AppSpacing.lg),
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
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
                              onPressed: provider.isMutating
                                  ? null
                                  : () => provider.reserve(
                                        widget.groupId,
                                        character,
                                      ),
                              semanticLabel:
                                  '${copy.reserveCharacter} ${character.name}',
                              child: Text(copy.reserveCharacter),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}