import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:file_selector/file_selector.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:provider/provider.dart';

import '../../../app/app_back_button.dart';
import '../../../app/app_router.dart';
import '../../../core/errors/failure.dart';
import '../../../core/l10n/app_strings.dart';
import '../../../core/media/media_reference.dart';
import '../../../core/loading/loading_state.dart';
import '../../../core/media/media_reference.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/pubget_design_system.dart';
import '../../authentication/providers/auth_provider.dart';
import '../../groups/models/chat_models.dart';
import '../../groups/screens/media_viewer_page.dart';
import '../../groups/services/conversation_realtime_state.dart';
import '../../groups/widgets/chat_contrast_theme.dart';
import '../../groups/widgets/chat_message_bubble.dart';
import '../../groups/widgets/chat_message_actions_overlay.dart';
import '../../groups/services/default_voice_capture.dart';
import '../../groups/services/voice_capture.dart';
import '../providers/private_chat_list_provider.dart';
  const PrivateChatScreen({
    required this.chatId,
    this.otherUserId,
    this.realtimeState,
    super.key,
  });

class PrivateChatScreen extends StatefulWidget {
  const PrivateChatScreen({required this.chatId, this.otherUserId, super.key});
  final ConversationRealtimeState? realtimeState;

  final String chatId;
  final String? otherUserId;

  @override
class _PrivateChatScreenState extends State<PrivateChatScreen>
    with WidgetsBindingObserver {
}

  ConversationRealtimeState? get _realtime => widget.realtimeState;
  Timer? _typingDebounce;
  Timer? _typingExpiry;
  Timer? _presenceHeartbeat;
  String? _typingUserId;
class _PrivateChatScreenState extends State<PrivateChatScreen> {
  final _controller = TextEditingController();
  final _scrollController = ScrollController();
  final Map<String, GlobalKey> _messageKeys = <String, GlobalKey>{};
  bool _initialized = false;
  bool _wasNearBottom = true;
  int _lastSeenMessageCount = 0;
  int _lastMarkedReadCount = -1;
  String? _lastNewestMessageId;
  int _newMessagesCount = 0;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _startPresenceHeartbeat();
    } else if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _presenceHeartbeat?.cancel();
      _presenceHeartbeat = null;
      _writePresence(false);
    }
  }

  void _writePresence(bool online) {
    final uid = _typingUserId;
    final realtime = _realtime;
    if (uid == null || realtime == null) return;
    unawaited(realtime.setPresence(
      scopeType: 'privateChats', scopeId: widget.chatId,
      userId: uid, online: online,
    ).catchError((_) {}));
  }

  void _startPresenceHeartbeat() {
    _writePresence(true);
    _presenceHeartbeat?.cancel();
    _presenceHeartbeat = Timer.periodic(
      const Duration(seconds: 45),
      (_) => _writePresence(true),
    );
  }

  late final VoiceCapture _voiceCapture = createDeviceVoiceCapture();
  bool _isRecordingVoice = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) return;
    _typingUserId = user.id;
    _startPresenceHeartbeat();
    _initialized = true;
    final user = context.read<AuthProvider>().currentUser;
    if (user == null) return;
    unawaited(
      context.read<PrivateChatProvider>().open(
        chatId: widget.chatId,
        currentUserId: user.id,
      ),
    );
    _scrollController.addListener(_onScroll);
  }

    WidgetsBinding.instance.removeObserver(this);
    _presenceHeartbeat?.cancel();
    _typingDebounce?.cancel();
    _typingExpiry?.cancel();
    final uid = _typingUserId;
    final realtime = _realtime;
    if (uid != null && realtime != null) {
      unawaited(realtime.setTyping(
        scopeType: 'privateChats', scopeId: widget.chatId,
        userId: uid, typing: false,
      ).catchError((_) {}));
      _writePresence(false);
    }
  @override
  void dispose() {
    unawaited(context.read<PrivateChatProvider>().leaveChat());
    unawaited(_voiceCapture.cancel());
    _controller.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final chat = context.watch<PrivateChatProvider>();
    final list = context.watch<PrivateChatListProvider>();
    final uid = context.watch<AuthProvider>().currentUser?.id ?? '';
    final summary = list.chats.where((item) => item.id == widget.chatId);
    final copy = AppStrings.of(context);
    final title = summary.isNotEmpty
        ? summary.first.otherDisplayName(uid)
        : (widget.otherUserId?.trim().isNotEmpty == true
              ? widget.otherUserId!
              : copy.pick('Private chat', 'محادثة خاصة'));
    final avatarUrl = summary.isNotEmpty
        ? summary.first.otherAvatarUrl(uid)
        : null;
    final contrast = ChatContrastTheme.fromBackground(null);
    _syncScrollAndReadReceipts(chat);
    return Scaffold(
      appBar: AppBar(
        leading:
            AppBackButton.maybeOf(context) ??
            AppBackButton(
              onPressed: () => AppNavigation.go(context, '/private'),
            ),
        titleSpacing: 0,
        title: Row(
          children: <Widget>[
            PubgetAvatar(
              imageUrl: avatarUrl,
              name: title,
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(title, overflow: TextOverflow.ellipsis),
                  if (summary.isNotEmpty)
                    StreamBuilder<Map<String, bool>>(
                      stream: _realtime.watchPresence(
                        scopeType: 'privateChats',
                        scopeId: widget.chatId,
                      ),
                      builder: (context, snapshot) {
                        final presence = snapshot.data;
                        if (presence == null) return const SizedBox.shrink();
                        final otherId = summary.first.otherUserId(uid);
                        if (!presence.containsKey(otherId)) {
                          return const SizedBox.shrink();
                        }
                        return Text(
                          presence[otherId] == true ? 'Online' : 'Offline',
                          style: Theme.of(context).textTheme.labelSmall,
                        );
                      },
                    ),
                ],
              ),
            ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(child: Text(title, overflow: TextOverflow.ellipsis)),
          IconButton(
            tooltip: list.isMuted(widget.chatId)
                ? 'Unmute conversation'
                : 'Mute conversation',
            onPressed: () => unawaited(
              list.setMuted(widget.chatId, !list.isMuted(widget.chatId)),
            ),
            icon: Icon(
              list.isMuted(widget.chatId)
                  ? Icons.notifications_off_outlined
                  : Icons.notifications_active_outlined,
            ),
          ),
          ],
        ),
        actions: <Widget>[
          IconButton(
            tooltip: copy.pick('Hide conversation', 'إخفاء المحادثة'),
            onPressed: () async {
              final result = await context
                  .read<PrivateChatProvider>()
                  .hideChat();
              if (!context.mounted) return;
              if (result.isSuccess) {
                await AppNavigation.go(context, '/private');
              }
            },
            icon: const Icon(Icons.delete_outline),
          ),
        ],
      ),
      body: DecoratedBox(
        decoration: contrast.background,
        child: ColoredBox(
          color: contrast.scrim,
          child: SafeArea(
            top: false,
            child: Column(
              children: <Widget>[
                if (chat.state == LoadingState.offline ||
                    chat.failure != null && chat.messages.isNotEmpty)
                  _OfflineBanner(failure: chat.failure),
                Expanded(
                  child: Stack(
                    children: <Widget>[
                      _MessageList(
                        chat: chat,
                        contrast: contrast,
                        currentUserId: uid,
                        controller: _scrollController,
                        onAction: _showActions,
                        onSwipeReply: (message) {
                          context
                              .read<PrivateChatProvider>()
                              .setReplyTarget(message);
                        },
                        onMediaTap: _openMedia,
                        messageKeys: _messageKeys,
                      ),
                      if (_newMessagesCount > 0)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: AppSpacing.sm,
                          child: Center(
                            child: Material(
                              elevation: 4,
                              color: Theme.of(
                                context,
                              ).colorScheme.primaryContainer,
                              borderRadius: BorderRadius.circular(22),
                              child: InkWell(
                                key: const Key('private-new-messages-chip'),
                                borderRadius: BorderRadius.circular(22),
                                onTap: _jumpToLatest,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 9,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      const Icon(
                                        Icons.keyboard_double_arrow_down,
                                        size: 18,
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        AppStrings.of(context).pick(
                                          '$_newMessagesCount new messages',
                                          '$_newMessagesCount رسائل جديدة',
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (chat.uploadProgress.isNotEmpty)
                  LinearProgressIndicator(
                    value: chat.uploadProgress.values.first,
                  ),
                if (chat.replyTarget != null)
                  _ReplyComposerBar(
                if (_typingUserId != null && _realtime != null)
                  StreamBuilder<Set<String>>(
                    stream: _realtime!.watchTyping(
                      scopeType: 'privateChats',
                      scopeId: widget.chatId,
                      currentUserId: _typingUserId!,
                    ),
                    builder: (context, snapshot) {
                      final count = snapshot.data?.length ?? 0;
                      if (count == 0) return const SizedBox.shrink();
                      return Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.md, vertical: 4,
                        ),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            'Typing…',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                      );
                    },
                  ),
                    message: chat.replyTarget!,
                    onClear: chat.clearReplyTarget,
                  onTypingChanged: _onTypingChanged,
                  ),
                _Composer(
                  controller: _controller,
                  onSend: _sendText,
                  onMedia: _pickMedia,
                  onFile: _pickFile,
                  onToggleVoice: _toggleVoiceRecording,
                  isRecordingVoice: _isRecordingVoice,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    _wasNearBottom =
        _scrollController.position.maxScrollExtent -
            _scrollController.position.pixels <
        180;
    if (_wasNearBottom && _newMessagesCount > 0 && mounted) {
      setState(() => _newMessagesCount = 0);
    }
    if (_scrollController.position.pixels < 180) {
      unawaited(context.read<PrivateChatProvider>().loadMore());
    }
    _queueReadReceiptCheck(context.read<PrivateChatProvider>());
  }

  void _syncScrollAndReadReceipts(PrivateChatProvider chat) {
    final count = chat.messages.length;
    final newestId = chat.messages.isEmpty ? null : chat.messages.last.id;
    final receivedNewerMessage =
        _lastNewestMessageId != null &&
        newestId != null &&
        newestId != _lastNewestMessageId;
    final shouldScroll =
        _wasNearBottom && count > 0 && count != _lastSeenMessageCount;
    _lastSeenMessageCount = count;
    _lastNewestMessageId = newestId;
    if (receivedNewerMessage && !_wasNearBottom && mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _wasNearBottom) return;
        setState(() => _newMessagesCount++);
      });
    }
    if (!shouldScroll && count == _lastMarkedReadCount) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (shouldScroll && _wasNearBottom) {
        _scrollToLatest();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (_wasNearBottom) _scrollToLatest();
        });
      }
      _queueReadReceiptCheck(chat);
    });
  }

  bool _readCheckQueued = false;
  String? _lastVisibleReadSignature;

  void _queueReadReceiptCheck(PrivateChatProvider chat) {
    if (_readCheckQueued) return;
    _readCheckQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _readCheckQueued = false;
      if (!mounted) return;
      final visible = _visibleMessages(chat);
      if (visible.isEmpty) return;
      final signature = visible.map((message) => message.id).join('|');
      if (signature == _lastVisibleReadSignature) return;
      _lastVisibleReadSignature = signature;
      _lastMarkedReadCount = chat.messages.length;
      unawaited(chat.markAsRead(visible));
    });
  }

  List<ChatMessage> _visibleMessages(PrivateChatProvider chat) {
    if (!_scrollController.hasClients) return const <ChatMessage>[];
    final viewportObject = _scrollController.position.context.storageContext
        .findRenderObject();
    if (viewportObject is! RenderBox) return const <ChatMessage>[];
    final viewportTop = viewportObject.localToGlobal(Offset.zero).dy;
    final viewportBottom = viewportTop + viewportObject.size.height;
    return chat.messages.where((message) {
      final context = _messageKeys[message.id]?.currentContext;
      final renderObject = context?.findRenderObject();
      if (renderObject is! RenderBox || !renderObject.hasSize) return false;
      final top = renderObject.localToGlobal(Offset.zero).dy;
      final bottom = top + renderObject.size.height;
      return bottom >= viewportTop && top <= viewportBottom;
    }).toList(growable: false);
  }

  void _scrollToLatest() {
    if (!_scrollController.hasClients) return;
    final target = _scrollController.position.maxScrollExtent;
    final current = _scrollController.position.pixels;
    if ((target - current).abs() < 1) return;
    _scrollController.jumpTo(target);
  }

  void _jumpToLatest() {
    if (!mounted) return;
    setState(() {
      _newMessagesCount = 0;
      _wasNearBottom = true;
  void _onTypingChanged(String value) {
    final uid = _typingUserId;
    final realtime = _realtime;
    if (uid == null || realtime == null) return;
    _typingDebounce?.cancel();
    _typingExpiry?.cancel();
    if (value.trim().isEmpty) {
      unawaited(realtime.setTyping(
        scopeType: 'privateChats', scopeId: widget.chatId,
        userId: uid, typing: false,
      ).catchError((_) {}));
      return;
    }
    _typingDebounce = Timer(const Duration(milliseconds: 350), () {
      unawaited(realtime.setTyping(
        scopeType: 'privateChats', scopeId: widget.chatId,
        userId: uid, typing: true,
      ).catchError((_) {}));
      _typingExpiry = Timer(const Duration(seconds: 5), () {
        unawaited(realtime.setTyping(
          scopeType: 'privateChats', scopeId: widget.chatId,
          userId: uid, typing: false,
        ).catchError((_) {}));
      });
    });
  }

    });
    _scrollToLatest();
  }

  Future<void> _sendText() async {
    final text = _controller.text;
    if (text.trim().isEmpty) return;
    _controller.clear();
    final user = context.read<AuthProvider>().currentUser;
    if (user == null) return;
    _wasNearBottom = true;
    unawaited(
      context.read<PrivateChatProvider>().sendText(
        chatId: widget.chatId,
        senderId: user.id,
        senderName: user.displayName?.trim().isNotEmpty == true
            ? user.displayName!
            : user.email,
        senderAvatar: user.avatarUrl ?? '',
        text: text,
      ),
    );
  }

  Future<void> _pickMedia(ImageSource source, bool video) async {
    final picker = ImagePicker();
    final selected = video
        ? await picker.pickVideo(source: source)
        : await picker.pickImage(source: source);
    if (selected == null || !mounted) return;
    final user = context.read<AuthProvider>().currentUser;
    if (user == null) return;
    final bytes = await selected.readAsBytes();
    final extension = selected.name.split('.').last.toLowerCase();
    final contentType = video
        ? videoContentTypeFor(selected.name)
        : (extension == 'png' ? 'image/png' : 'image/jpeg');
    if (!mounted) return;
    await context.read<PrivateChatProvider>().sendMedia(
      chatId: widget.chatId,
      senderId: user.id,
      senderName: user.displayName?.trim().isNotEmpty == true
          ? user.displayName!
          : user.email,
      senderAvatar: user.avatarUrl ?? '',
      bytes: bytes,
      fileName: selected.name,
      contentType: contentType,
    );
  }

  Future<void> _pickFile() async {
    final file = await openFile(
      acceptedTypeGroups: <XTypeGroup>[
        const XTypeGroup(label: 'Documents', extensions: <String>['pdf', 'txt']),
      ],
    );
    if (file == null || !mounted) return;
    final size = await file.length();
    if (size <= 0 || size > 25 * 1024 * 1024) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Choose a file between 1 byte and 25 MB.')),
      );
      return;
    }
    final extension = file.name.split('.').last.toLowerCase();
    final contentType = extension == 'pdf' ? 'application/pdf' : '';
    if (contentType.isEmpty) return;
    final user = context.read<AuthProvider>().currentUser;
    if (user == null) return;
    await context.read<PrivateChatProvider>().sendMedia(
      chatId: widget.chatId,
      senderId: user.id,
      senderName: user.displayName?.trim().isNotEmpty == true
          ? user.displayName!
          : user.email,
      senderAvatar: user.avatarUrl ?? '',
      bytes: await file.readAsBytes(),
      fileName: file.name,
      contentType: contentType,
    );
  }

  Future<void> _toggleVoiceRecording() async {
    if (!_voiceCapture.isRecording) {
      try {
        await _voiceCapture.start();
        if (mounted) setState(() => _isRecordingVoice = true);
      } catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Could not start voice recording: $error')),
          );
        }
      }
      return;
    }

    try {
      final clip = await _voiceCapture.stop();
      if (mounted) setState(() => _isRecordingVoice = false);
      if (clip == null || !mounted) return;
      final user = context.read<AuthProvider>().currentUser;
      if (user == null) return;
      await context.read<PrivateChatProvider>().sendMedia(
        chatId: widget.chatId,
        senderId: user.id,
        senderName: user.displayName?.trim().isNotEmpty == true
            ? user.displayName!
            : user.email,
        senderAvatar: user.avatarUrl ?? '',
        bytes: clip.bytes,
        fileName: clip.fileName,
        contentType: clip.contentType,
      );
    } catch (error) {
      if (mounted) {
        setState(() => _isRecordingVoice = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not send voice message: $error')),
        );
      }
    }
  }

  Future<void> _openMedia(ChatMessage message) async {
    if (message.type == ChatMessageType.file) {
      final url = await resolveMediaDownloadUrl(message.mediaUrl ?? '');
      if (url != null) await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      return;
    }
    final media = context
        .read<PrivateChatProvider>()
        .messages
        .where((item) => item.isMedia && item.type != ChatMessageType.file && !item.isDeleted)
        .toList(growable: false);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MediaViewerPage(
          messages: media,
          initialIndex: media.indexWhere((item) => item.id == message.id),
        ),
      ),
    );
  }

  Future<void> _showActions(ChatMessage message, Rect bubbleRect) async {
    final user = context.read<AuthProvider>().currentUser;
    final isMine = user != null && message.senderId == user.id;
    final copy = AppStrings.of(context);
    final result = await showChatMessageActions(
      context,
      message: message,
      isMine: isMine,
      contrast: ChatContrastTheme.fromBackground(null),
      bubbleRect: bubbleRect,
      canEdit: false,
      canCopy:
          message.text?.trim().isNotEmpty == true &&
          !message.isDeleted &&
          !message.isMedia,
      canReply: !message.isDeleted,
      canForward: false,
      canDelete: isMine && !message.isDeleted,
      canPin: false,
      canReport: false,
      canReact: false,
      canStar: false,
      canInfo: false,
      isStarred: false,
    );
    if (!mounted || result == null) return;
    final chat = context.read<PrivateChatProvider>();
    switch (result.action) {
      case ChatMessageAction.reply:
        chat.setReplyTarget(message);
        return;
      case ChatMessageAction.copy:
        await Clipboard.setData(ClipboardData(text: message.text ?? ''));
        return;
      case ChatMessageAction.delete:
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(copy.pick('Delete message?', 'حذف الرسالة؟')),
            content: Text(
              copy.pick(
                'This message will be removed from the conversation.',
                'ستتم إزالة هذه الرسالة من المحادثة.',
              ),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: Text(copy.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: Text(copy.delete),
              ),
            ],
          ),
        );
        if (confirmed != true || !mounted) return;
        final deleteResult = await chat.deleteMessage(message.id);
        if (!mounted || deleteResult.isSuccess) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              deleteResult.failureOrNull?.message ??
                  copy.pick('Unable to delete message', 'تعذر حذف الرسالة'),
            ),
          ),
        );
        return;
      case ChatMessageAction.dismiss:
      case ChatMessageAction.forward:
      case ChatMessageAction.pin:
      case ChatMessageAction.star:
      case ChatMessageAction.edit:
      case ChatMessageAction.info:
      case ChatMessageAction.react:
      case ChatMessageAction.report:
        return;
    }
  }
}

class _MessageList extends StatelessWidget {
  const _MessageList({
    required this.chat,
    required this.contrast,
    required this.currentUserId,
    required this.controller,
    required this.onAction,
    required this.onSwipeReply,
    required this.onMediaTap,
    required this.messageKeys,
  });

  final PrivateChatProvider chat;
  final ChatContrastTheme contrast;
  final String currentUserId;
  final ScrollController controller;
    final void Function(ChatMessage message, Rect rect) onAction;
  final ValueChanged<ChatMessage> onSwipeReply;
  final ValueChanged<ChatMessage> onMediaTap;
  final Map<String, GlobalKey> messageKeys;

  @override
  Widget build(BuildContext context) {
    if (chat.messages.isEmpty) {
      if (chat.state == LoadingState.loading) {
        return const PubgetPageLoading();
      }
      if (chat.state == LoadingState.offline) {
        return PubgetFailureStateView(
          failure: chat.failure,
          offlineHint: true,
          message: AppStrings.of(context).cachedMessagesUnavailable,
        );
      }
      if (chat.state == LoadingState.error) {
        return PubgetFailureStateView(
          failure: chat.failure,
          message: AppStrings.of(context).messagesCouldNotLoad,
        );
      }
      final copy = AppStrings.of(context);
      return PubgetEmptyState(
        title: copy.startConversation,
        message: copy.pick(
          'Messages in this private chat will appear here.',
          'ستظهر رسائل هذه المحادثة الخاصة هنا.',
        ),
        icon: Icons.forum_outlined,
      );
    }
    return ListView.builder(
      controller: controller,
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      itemCount: chat.messages.length + (chat.hasMore ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == 0 && chat.hasMore) {
          final loading = chat.state == LoadingState.loadingMore;
          return TextButton.icon(
            onPressed: loading ? null : chat.loadMore,
            icon: loading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.history),
            label: Text(AppStrings.of(context).loadOlderMessages),
          );
        }
        final message = chat.messages[index - (chat.hasMore ? 1 : 0)];
        if (message.sendState == ChatSendState.failed) {
          return _FailedMessage(message: message);
        }
        return ChatMessageBubble(
          key: messageKeys.putIfAbsent(message.id, GlobalKey.new),
          message: message,
          isMine: message.senderId == currentUserId,
          contrast: contrast,
          showSenderRole: false,
           onLongPress: (rect) => onAction(message, rect),
          onSwipeReply: () => onSwipeReply(message),
          onMediaTap: message.isMedia ? () => onMediaTap(message) : null,
          onRetryMedia: context.read<PrivateChatProvider>().retry,
        );
      },
    );
  }
    required this.onTypingChanged,
}

class _FailedMessage extends StatelessWidget {
  const _FailedMessage({required this.message});

  final ChatMessage message;

  final ValueChanged<String> onTypingChanged;
  @override
  Widget build(BuildContext context) {
    final chat = context.read<PrivateChatProvider>();
    final copy = AppStrings.of(context);
    return Card(
      key: ValueKey<String>('failed-${message.id}'),
      color: Theme.of(context).colorScheme.errorContainer,
      margin: const EdgeInsets.all(AppSpacing.sm),
      child: ListTile(
        leading: const Icon(Icons.error_outline),
        title: Text(message.text ?? copy.mediaMessage),
        subtitle: Text(copy.chatSendFailureLabel(message.failureMessage)),
        trailing: Wrap(
          children: <Widget>[
            IconButton(
              tooltip: copy.retry,
              onPressed: () => chat.retry(message),
              icon: const Icon(Icons.refresh),
            ),
            IconButton(
              tooltip: copy.deleteFailedMessage,
              onPressed: () => chat.removeFailed(message.id),
              icon: const Icon(Icons.delete_outline),
            ),
          ],
        ),
      ),
    );
  }
}

class _Composer extends StatelessWidget {
  const _Composer({
    required this.controller,
    required this.onSend,
                onChanged: onTypingChanged,
    required this.onMedia,
    required this.onFile,
    required this.onToggleVoice,
    required this.isRecordingVoice,
  });

  final TextEditingController controller;
  final VoidCallback onSend;
  final void Function(ImageSource source, bool video) onMedia;
  final VoidCallback onFile;
  final VoidCallback onToggleVoice;
  final bool isRecordingVoice;

  @override
  Widget build(BuildContext context) {
    final copy = AppStrings.of(context);
    return Material(
      color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.96),
      elevation: 8,
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.sm),
        child: Row(
          children: <Widget>[
            PopupMenuButton<String>(
               tooltip: copy.pick('Attachments', 'المرفقات'),
              icon: const Icon(Icons.add_circle_outline),
              onSelected: (value) {
                if (value == 'image') onMedia(ImageSource.gallery, false);
                if (value == 'video') onMedia(ImageSource.gallery, true);
                if (value == 'file') onFile();
              },
               itemBuilder: (_) => <PopupMenuEntry<String>>[
                PopupMenuItem(
                  value: 'image',
                  child: Text(copy.pick('Image', 'صورة')),
                ),
                PopupMenuItem(
                  value: 'video',
                  child: Text(copy.pick('Video', 'فيديو')),
                ),
                PopupMenuItem(
                  value: 'file',
                  child: Text(copy.pick('PDF document', 'ملف PDF')),
                ),
              ],
            ),
            Expanded(
              child: TextField(
                controller: controller,
                minLines: 1,
                maxLines: 5,
                textInputAction: TextInputAction.newline,
                 decoration: InputDecoration(
                   hintText: copy.pick('Message privately', 'راسل بشكل خاص'),
                  isDense: true,
                ),
              ),
            ),
            IconButton(
              tooltip: isRecordingVoice
                  ? copy.pick('Stop recording and send', 'إيقاف التسجيل والإرسال')
                  : copy.pick('Record voice message', 'تسجيل رسالة صوتية'),
              onPressed: onToggleVoice,
              color: isRecordingVoice ? Theme.of(context).colorScheme.error : null,
              icon: Icon(isRecordingVoice ? Icons.stop_circle : Icons.mic),
            ),
            IconButton(
               tooltip: copy.pick('Send message', 'إرسال الرسالة'),
              onPressed: onSend,
              icon: const Icon(Icons.send_rounded),
            ),
          ],
        ),
      ),
    );
  }
}

class _ReplyComposerBar extends StatelessWidget {
  const _ReplyComposerBar({required this.message, required this.onClear});

  final ChatMessage message;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final copy = AppStrings.of(context);
    final preview = message.replyPreview ??
        message.text ??
        (message.isMedia ? 'Media message' : 'Message');
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: ListTile(
        dense: true,
        leading: const Icon(Icons.reply_rounded),
         title: Text(copy.pick('Replying to message', 'الرد على الرسالة')),
        subtitle: Text(preview, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: IconButton(
           tooltip: copy.pick('Cancel reply', 'إلغاء الرد'),
          onPressed: onClear,
          icon: const Icon(Icons.close),
        ),
      ),
    );
  }
}

class _OfflineBanner extends StatelessWidget {
  const _OfflineBanner({this.failure});

  final Failure? failure;

  @override
  Widget build(BuildContext context) {
    final copy = AppStrings.of(context);
    // Cached messages stay readable while a refresh fails. The banner must
    // still say *which* failure it is: a backend outage is not "you are
    // offline", and raw backend text must never reach the user.
    final typed = failure;
    final kind = typed == null
        ? PubgetFailureKind.offline
        : classifyPubgetFailure(
            typed,
            linkStatus: readNetworkStatus(context),
          );
    final message = kind == PubgetFailureKind.offline
        ? copy.pick(
            'You are offline. Failed sends can be retried.',
            'أنت غير متصل. يمكنك إعادة إرسال الرسائل الفاشلة.',
          )
        : copy.serviceUnavailableMessage;
    return Material(
      color: Theme.of(context).colorScheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.sm),
        child: Text(message),
      ),
    );
  }
}
