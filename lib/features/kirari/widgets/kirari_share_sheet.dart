import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/links/pubget_links.dart';
import '../../../core/loading/loading_state.dart';
import '../../../core/widgets/pubget_states.dart';
import '../../authentication/providers/auth_provider.dart';
import '../../groups/providers/chat_provider.dart';
import '../../groups/providers/group_provider.dart';
import '../../private_chat/providers/private_chat_list_provider.dart';
import '../../private_chat/providers/private_chat_provider.dart';
import '../l10n/kirari_copy.dart';

/// Sends a canonical Kirari link through Pubget's existing group/private chat
/// message pipelines. The server still verifies membership and chat access.
abstract final class KirariShareSheet {
  static Future<void> show(
    BuildContext context, {
    required String reelId,
    required String caption,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _KirariShareSheet(reelId: reelId, caption: caption),
    );
  }
}

class _KirariShareSheet extends StatefulWidget {
  const _KirariShareSheet({required this.reelId, required this.caption});

  final String reelId;
  final String caption;

  @override
  State<_KirariShareSheet> createState() => _KirariShareSheetState();
}

class _KirariShareSheetState extends State<_KirariShareSheet> {
  String? _sendingId;

  Future<void> _send({required String id, required bool isGroup}) async {
    if (_sendingId != null) return;
    final user = context.read<AuthProvider>().currentUser;
    if (user == null) return;
    setState(() => _sendingId = id);
    final copy = KirariCopy.of(context);
    final link = PubgetLinks.reel(widget.reelId);
    final message = copy.shareMessage(
      widget.caption.trim().isEmpty ? link : '${widget.caption.trim()}\n$link',
    );
    try {
      if (isGroup) {
        final chat = context.read<ChatProvider>();
        if (chat.groupId != null && chat.groupId != id) {
          throw StateError(copy.shareChatBusy);
        }
        final alreadyActive = chat.groupId == id;
        final previousFailure = chat.failure;
        try {
          await chat.open(groupId: id, currentUserId: user.id);
          await chat.sendText(
            groupId: id,
            senderId: user.id,
            senderName: user.displayName?.trim().isNotEmpty == true
                ? user.displayName!.trim()
                : user.email,
            senderAvatar: user.avatarUrl ?? '',
            senderRole: '',
            text: message,
          );
          final failure = chat.failure;
          if (failure != null && !identical(failure, previousFailure)) {
            throw StateError(failure.message);
          }
        } finally {
          if (!alreadyActive) await chat.leaveGroup(groupId: id);
        }
      } else {
        final chat = context.read<PrivateChatProvider>();
        if (chat.chatId != null && chat.chatId != id) {
          throw StateError(copy.shareChatBusy);
        }
        final alreadyActive = chat.chatId == id;
        final previousFailure = chat.failure;
        try {
          await chat.open(chatId: id, currentUserId: user.id);
          await chat.sendText(
            chatId: id,
            senderId: user.id,
            senderName: user.displayName?.trim().isNotEmpty == true
                ? user.displayName!.trim()
                : user.email,
            senderAvatar: user.avatarUrl ?? '',
            text: message,
          );
          final failure = chat.failure;
          if (failure != null && !identical(failure, previousFailure)) {
            throw StateError(failure.message);
          }
        } finally {
          if (!alreadyActive) await chat.leaveChat();
        }
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(copy.shareSent)),
      );
      Navigator.of(context).pop();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(copy.shareFailed)),
        );
      }
    } finally {
      if (mounted) setState(() => _sendingId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final copy = KirariCopy.of(context);
    final user = context.watch<AuthProvider>().currentUser;
    final groupProvider = context.watch<GroupProvider>();
    final privateChats = context.watch<PrivateChatListProvider>();
    final groups = groupProvider.joinedGroups;
    final chats = privateChats.visibleChats;
    final isLoading = groups.isEmpty && chats.isEmpty &&
        (groupProvider.joinedState == LoadingState.initial ||
            groupProvider.joinedState == LoadingState.loading ||
            privateChats.state == LoadingState.initial ||
            privateChats.state == LoadingState.loading);
    final hasLoadError = groups.isEmpty && chats.isEmpty &&
        (groupProvider.joinedFailure != null || privateChats.failure != null);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        16,
        16,
        16 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.75,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(copy.shareToPubget, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            if (user == null)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(copy.signInRequired),
              )
            else if (isLoading)
              const Padding(
                padding: EdgeInsets.all(24),
                child: PubgetPageLoading(compact: true),
              )
            else if (hasLoadError)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(copy.shareLoadError),
              )
            else if (groups.isEmpty && chats.isEmpty)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(copy.noConversations),
              )
            else
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    if (groups.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Text(copy.groups, style: Theme.of(context).textTheme.titleSmall),
                      ),
                      ...groups.map((group) => ListTile(
                        leading: const CircleAvatar(child: Icon(Icons.groups_outlined)),
                        title: Text(group.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                        trailing: _sendingId == group.id
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.send_outlined),
                        enabled: _sendingId == null,
                        onTap: () => _send(id: group.id, isGroup: true),
                      )),
                    ],
                    if (chats.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Text(copy.privateChats, style: Theme.of(context).textTheme.titleSmall),
                      ),
                      ...chats.map((chat) {
                        final name = chat.otherDisplayName(user.id);
                        return ListTile(
                          leading: const CircleAvatar(child: Icon(Icons.person_outline)),
                          title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
                          trailing: _sendingId == chat.id
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.send_outlined),
                          enabled: _sendingId == null,
                          onTap: () => _send(id: chat.id, isGroup: false),
                        );
                      }),
                    ],
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
