import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:audioplayers/audioplayers.dart';

import '../../../core/constants/rank_colors.dart';
import '../../../core/l10n/app_strings.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/widgets/pubget_design_system.dart';
import '../../../core/media/media_reference.dart';
import '../data/sticker_catalog.dart';
import '../models/chat_models.dart';
import '../models/group_models.dart';
import 'chat_contrast_theme.dart';
import 'chat_special_cards.dart';

/// WhatsApp-faithful group chat bubble with shrink-wrap, tails, and rich cards.
class ChatMessageBubble extends StatelessWidget {
  const ChatMessageBubble({
    required this.message,
    required this.isMine,
    required this.contrast,
    required this.onLongPress,
    this.onSwipeReply,
    this.onAvatarTap,
    this.onReplyQuoteTap,
    required this.onMediaTap,
    this.onStickerTap,
    this.onEventTap,
    this.onGameTap,
    this.onAudioTap,
    this.onWelcomeMember,
    this.replyPreview,
    this.showSenderRole = true,
    this.showTail = true,
    this.showAvatar = true,
    this.showHeader = true,
    this.isStarred = false,
    this.mediaHost,
    this.onRetryMedia,
    super.key,
  });

  final ChatMessage message;
  final bool isMine;
  final ChatContrastTheme contrast;

  /// Long-press (500ms) — receives the bubble's global rect for the overlay.
  final ValueChanged<Rect> onLongPress;
  final VoidCallback? onSwipeReply;
  final VoidCallback? onAvatarTap;

  /// Tapping the quote of a replied-to message reveals the original.
  final ValueChanged<String>? onReplyQuoteTap;
  final VoidCallback? onMediaTap;
  final VoidCallback? onStickerTap;
  final VoidCallback? onEventTap;
  final VoidCallback? onGameTap;
  final VoidCallback? onAudioTap;
  final VoidCallback? onWelcomeMember;
  final String? replyPreview;
  final bool showSenderRole;
  final bool showTail;
  final bool showAvatar;
  final bool showHeader;
  final bool isStarred;

  /// Owning conversation's upload surface (optimistic preview + progress) and
  /// the retry action for a failed media send. Injected by the screen that owns
  /// the conversation so a 1:1 bubble never reads the group provider.
  final ChatMediaUploadHost? mediaHost;
  final ValueChanged<ChatMessage>? onRetryMedia;

  static const double maxWidthFraction = 0.78;
  static const double avatarSize = 32;
  static const double bubbleRadius = 10;

  @override
  Widget build(BuildContext context) {
    if (message.type == ChatMessageType.game) {
      return ChatGameLobbyCard(
        message: message,
        contrast: contrast,
        onJoin: onGameTap,
      );
    }
    if (message.type == ChatMessageType.event) {
      return ChatEventCard(
        message: message,
        contrast: contrast,
        onOpen: onEventTap,
      );
    }
    if (message.isDebateCard) {
      return ChatDebateCard(
        message: message,
        contrast: contrast,
        onReply: () => onLongPress(Rect.zero),
      );
    }
    if (message.isMemberJoinedCard) {
      return ChatNewMemberCard(
        message: message,
        contrast: contrast,
        onWelcome: onWelcomeMember,
      );
    }
    if (message.type == ChatMessageType.system) {
      return _SystemChip(message: message, contrast: contrast);
    }

    final copy = AppStrings.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final parentW =
            constraints.maxWidth.isFinite && constraints.maxWidth > 0
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        final maxBubble = parentW * maxWidthFraction;

        if (message.isDeleted) {
          return _DeletedBubble(
            message: message,
            isMine: isMine,
            contrast: contrast,
            maxWidth: maxBubble * 0.72,
            label: copy.messageDeleted,
            onLongPress: () => onLongPress(Rect.zero),
          );
        }

        final sticker = message.type == ChatMessageType.sticker;
        final textColor = isMine
            ? contrast.outgoingText
            : contrast.incomingText;
        final alignment = isMine
            ? AlignmentDirectional.centerEnd
            : AlignmentDirectional.centerStart;
        final avatarGap = (!isMine && showAvatar) ? avatarSize + 6 : 0.0;
        final bubbleMax = (maxBubble - avatarGap).clamp(120.0, parentW);

        return Semantics(
          label: '${copy.messageFrom} ${message.senderName}',
          child: Align(
            alignment: alignment,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(
                start: 10,
                end: 10,
                top: 2,
                bottom: 6,
              ),
              child: _SwipeReplyDetector(
                enabled: onSwipeReply != null,
                onSwipeReply: onSwipeReply,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: <Widget>[
                    if (!isMine && showAvatar) ...[
                      PubgetAvatar(
                        imageUrl: message.senderAvatar,
                        name: message.senderName,
                        size: PubgetAvatarSize.small,
                        onTap: onAvatarTap,
                      ),
                      const SizedBox(width: 6),
                    ] else if (!isMine && !showAvatar)
                      const SizedBox(width: avatarSize + 6),
                    ConstrainedBox(
                      key: ValueKey<String>('message-${message.id}'),
                      constraints: BoxConstraints(maxWidth: bubbleMax),
                      child: Builder(
                        builder: (bubbleContext) {
                          return _LongPress500(
                            onLongPress: () {
                              final box =
                                  bubbleContext.findRenderObject()
                                      as RenderBox?;
                              final rect = (box != null && box.hasSize)
                                  ? (box.localToGlobal(Offset.zero) & box.size)
                                  : Rect.zero;
                              onLongPress(rect);
                            },
                            child: Stack(
                              clipBehavior: Clip.none,
                              children: <Widget>[
                                Padding(
                                  padding: EdgeInsets.only(
                                    bottom: message.reactions.isNotEmpty
                                        ? 10
                                        : 0,
                                  ),
                                  child: sticker
                                      ? _StickerColumn(
                                          message: message,
                                          isMine: isMine,
                                          textColor: textColor,
                                          showSenderRole: showSenderRole,
                                          showHeader: showHeader,
                                          isStarred: isStarred,
                                          maxWidth: bubbleMax,
                                          onMediaTap: onMediaTap,
                                          onReplyQuoteTap: onReplyQuoteTap,
                                          onStickerTap: onStickerTap,
                                          mediaHost: mediaHost,
                                          onRetryMedia: onRetryMedia,
                                        )
                                      : _BubbleChrome(
                                          isMine: isMine,
                                          contrast: contrast,
                                          showTail: showTail,
                                          child: _BubbleBody(
                                            message: message,
                                            isMine: isMine,
                                            textColor: textColor,
                                            showSenderRole: showSenderRole,
                                            showHeader: showHeader,
                                            isStarred: isStarred,
                                            maxWidth: bubbleMax,
                                            onReplyQuoteTap: onReplyQuoteTap,
                                            replyPreview: replyPreview,
                                            onMediaTap: onMediaTap,
                                            onAudioTap: onAudioTap,
                                            mediaHost: mediaHost,
                                            onRetryMedia: onRetryMedia,
                                          ),
                                        ),
                                ),
                                if (message.reactions.isNotEmpty)
                                  PositionedDirectional(
                                    start: isMine ? null : 8,
                                    end: isMine ? 8 : null,
                                    bottom: -2,
                                    child: _ReactionPills(
                                      reactions: message.reactions,
                                    ),
                                  ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _BubbleChrome extends StatelessWidget {
  const _BubbleChrome({
    required this.isMine,
    required this.contrast,
    required this.showTail,
    required this.child,
  });

  final bool isMine;
  final ChatContrastTheme contrast;
  final bool showTail;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final radius = ChatMessageBubble.bubbleRadius;
    // Tail on the bottom trailing corner of the first message in a cluster.
    final borderRadius = BorderRadius.only(
      topLeft: Radius.circular(radius),
      topRight: Radius.circular(radius),
      bottomLeft: Radius.circular(isMine ? radius : (showTail ? 2 : radius)),
      bottomRight: Radius.circular(isMine ? (showTail ? 2 : radius) : radius),
    );
    return Stack(
      clipBehavior: Clip.none,
      children: <Widget>[
        DecoratedBox(
          decoration: BoxDecoration(
            color: isMine ? contrast.outgoingBubble : contrast.incomingBubble,
            borderRadius: borderRadius,
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: contrast.shadow.withValues(alpha: 0.25),
                blurRadius: 2,
                offset: const Offset(0, 1),
              ),
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 6, 10, 5),
            child: child,
          ),
        ),
        if (showTail)
          Positioned(
            bottom: 0,
            right: isMine ? -6 : null,
            left: isMine ? null : -6,
            child: CustomPaint(
              size: const Size(8, 10),
              painter: _BubbleTailPainter(
                color: isMine
                    ? contrast.outgoingBubble
                    : contrast.incomingBubble,
                isMine: isMine,
              ),
            ),
          ),
      ],
    );
  }
}

class _BubbleTailPainter extends CustomPainter {
  _BubbleTailPainter({required this.color, required this.isMine});

  final Color color;
  final bool isMine;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path();
    if (isMine) {
      path
        ..moveTo(0, 0)
        ..lineTo(size.width, size.height)
        ..lineTo(0, size.height)
        ..close();
    } else {
      path
        ..moveTo(size.width, 0)
        ..lineTo(0, size.height)
        ..lineTo(size.width, size.height)
        ..close();
    }
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _BubbleTailPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.isMine != isMine;
}

class _BubbleBody extends StatelessWidget {
  const _BubbleBody({
    required this.message,
    required this.isMine,
    required this.textColor,
    required this.showSenderRole,
    required this.showHeader,
    required this.isStarred,
    required this.maxWidth,
    this.onReplyQuoteTap,
    required this.replyPreview,
    required this.onMediaTap,
    required this.onAudioTap,
    this.mediaHost,
    this.onRetryMedia,
  });

  final ChatMessage message;
  final bool isMine;
  final Color textColor;
  final bool showSenderRole;
  final bool showHeader;
  final bool isStarred;

  /// Bubble's own max width, already net of the avatar gutter. Media uses it to
  /// resolve an exact box instead of relying on an intrinsic pass.
  final double maxWidth;
  final ValueChanged<String>? onReplyQuoteTap;
  final String? replyPreview;
  final VoidCallback? onMediaTap;
  final VoidCallback? onAudioTap;
  final ChatMediaUploadHost? mediaHost;
  final ValueChanged<ChatMessage>? onRetryMedia;

  @override
  Widget build(BuildContext context) {
    final copy = AppStrings.of(context);
    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (showHeader)
            _SenderHeader(
              name: message.senderName,
              accountName: message.senderAccountName,
              role: message.senderRole,
              showRole: showSenderRole,
              badgeOnly: isMine,
              alignEnd: isMine,
            ),
          if (message.forwardedFrom != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Text(
                copy.forwarded,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: textColor.withValues(alpha: 0.75),
                  fontStyle: FontStyle.italic,
                  fontSize: 11,
                ),
              ),
            ),
          if ((replyPreview ?? message.replyPreview) != null) ...[
            _ReplyQuote(
              text: replyPreview ?? message.replyPreview!,
              textColor: textColor,
              isMine: isMine,
              onTap: message.replyToMessageId == null
                  ? null
                  : () => onReplyQuoteTap?.call(message.replyToMessageId!),
            ),
            const SizedBox(height: 4),
          ],
        _MessageContent(
          message: message,
          textColor: textColor,
          maxWidth: maxWidth,
          onMediaTap: onMediaTap,
          onAudioTap: onAudioTap,
          mediaHost: mediaHost,
          onRetryMedia: onRetryMedia,
        ),
        const SizedBox(height: 2),
        _TimeStatusRow(
          message: message,
          isMine: isMine,
          textColor: textColor,
          isStarred: isStarred,
        ),
      ],
    );
    // IntrinsicWidth costs a second layout pass over everything inside it, and
    // with an image that meant intrinsifying the raster as well. Media now
    // resolves a concrete box up front, so only text/sticker rows — cheap
    // children — still need the shrink-wrap pass.
    if (message.hasDisplayMedia) return column;
    return IntrinsicWidth(child: column);
  }
}

class _StickerColumn extends StatelessWidget {
  const _StickerColumn({
    required this.message,
    required this.isMine,
    required this.textColor,
    required this.showSenderRole,
    required this.showHeader,
    required this.isStarred,
    required this.maxWidth,
    required this.onMediaTap,
    this.onReplyQuoteTap,
    this.onStickerTap,
    this.mediaHost,
    this.onRetryMedia,
  });

  final ChatMessage message;
  final bool isMine;
  final Color textColor;
  final bool showSenderRole;
  final bool showHeader;
  final bool isStarred;
  final double maxWidth;
  final VoidCallback? onMediaTap;
  final ValueChanged<String>? onReplyQuoteTap;
  final VoidCallback? onStickerTap;
  final ChatMediaUploadHost? mediaHost;
  final ValueChanged<ChatMessage>? onRetryMedia;

  @override
  Widget build(BuildContext context) {
    return IntrinsicWidth(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (showHeader)
            Padding(
              padding: const EdgeInsets.only(bottom: 4, left: 4, right: 4),
              child: _SenderHeader(
                name: message.senderName,
                role: message.senderRole,
                showRole: showSenderRole,
                badgeOnly: isMine,
                alignEnd: isMine,
              ),
            ),
          _MessageContent(
            message: message,
            textColor: textColor,
            maxWidth: maxWidth,
            onMediaTap: onMediaTap,
            onStickerTap: onStickerTap,
            onAudioTap: null,
            mediaHost: mediaHost,
            onRetryMedia: onRetryMedia,
          ),
          Padding(
            padding: const EdgeInsetsDirectional.only(top: 2, start: 4),
            child: _TimeStatusRow(
              message: message,
              isMine: isMine,
              textColor: textColor,
              isStarred: isStarred,
            ),
          ),
        ],
      ),
    );
  }
}

class _SenderHeader extends StatelessWidget {
  const _SenderHeader({
    required this.name,
    this.accountName = '',
    required this.role,
    required this.showRole,
    this.badgeOnly = false,
    this.alignEnd = false,
  });

  final String name;
  final String accountName;
  final String role;
  final bool showRole;

  /// Own bubbles: rank badge only (no display name).
  final bool badgeOnly;
  final bool alignEnd;

  @override
  Widget build(BuildContext context) {
    final rank = parsePubgetRank(role);
    final showBadge = showRole && rankShowsBubbleBadge(rank);
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Align(
        alignment: alignEnd
            ? AlignmentDirectional.centerEnd
            : AlignmentDirectional.centerStart,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            // Badge first in Row = visual right in RTL (app default).
            if (showBadge) ...[
              _RankBadgeGlow(rank: rank, size: badgeOnly ? 18 : 16),
              if (!badgeOnly) const SizedBox(width: 4),
            ],
            if (!badgeOnly)
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: pubgetRankNameTextStyle(rank, fontSize: 13),
                    ),
                    if (accountName.trim().isNotEmpty &&
                        accountName.trim() != name.trim())
                      Text(
                        AppStrings.of(context).pick(
                          'Account: $accountName',
                          'الحساب: $accountName',
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                          fontSize: 10,
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Rank badge with progressive glow — higher ranks shine brighter.
class _RankBadgeGlow extends StatelessWidget {
  const _RankBadgeGlow({required this.rank, this.size = 16});

  final PubgetRank rank;
  final double size;

  @override
  Widget build(BuildContext context) {
    final asset = pubgetRankBadgeAsset(rank);
    final glow = rankBadgeGlowColor(rank);
    final strength = rankBadgeGlowStrength(rank);
    final blur = 2.0 + (strength * 10.0);
    final spread = strength * 1.4;
    final fallback = Icon(Icons.military_tech, size: size, color: glow);

    final image = asset == null
        ? fallback
        : Image.asset(
            asset,
            width: size,
            height: size,
            fit: BoxFit.contain,
            filterQuality: FilterQuality.medium,
            errorBuilder: (_, _, _) => fallback,
          );

    final badged = rank == PubgetRank.shogun
        ? Container(
            width: size + 2,
            height: size + 2,
            padding: const EdgeInsets.all(1),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: RankColors.shogunGold, width: 1.2),
            ),
            child: image,
          )
        : image;

    return SizedBox(
      width: size + 4,
      height: size + 4,
      child: Center(
        child: DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: glow.withValues(alpha: 0.25 + strength * 0.55),
                blurRadius: blur,
                spreadRadius: spread,
              ),
              if (strength >= 0.55)
                BoxShadow(
                  color: glow.withValues(alpha: 0.18 + strength * 0.25),
                  blurRadius: blur * 1.6,
                  spreadRadius: spread * 0.4,
                ),
            ],
          ),
          child: badged,
        ),
      ),
    );
  }
}

Color roleColor(String role, {bool isDarkMode = false}) =>
    rankColorForRoleString(role, isDarkMode: isDarkMode);

class _TimeStatusRow extends StatelessWidget {
  const _TimeStatusRow({
    required this.message,
    required this.isMine,
    required this.textColor,
    required this.isStarred,
  });

  final ChatMessage message;
  final bool isMine;
  final Color textColor;
  final bool isStarred;

  @override
  Widget build(BuildContext context) {
    final copy = AppStrings.of(context);
    final muted = textColor.withValues(alpha: 0.65);
    return Align(
      alignment: AlignmentDirectional.centerEnd,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (isStarred) ...[
            Icon(Icons.star, size: 12, color: muted),
            const SizedBox(width: 3),
          ],
          if (message.disappearing) ...[
            Icon(Icons.timer_outlined, size: 12, color: muted),
            const SizedBox(width: 3),
          ],
          Text(
            formatChatTime(message.createdAt, copy),
            style: TextStyle(color: muted, fontSize: 11, height: 1),
          ),
          if (message.editedAt != null)
            Text(
              ' · ${copy.edited}',
              style: TextStyle(color: muted, fontSize: 11, height: 1),
            ),
          if (isMine) ...[
            const SizedBox(width: 3),
            MessageDeliveryIndicator(
              sendState: message.sendState,
              deliveryState: message.deliveryState,
              size: 14,
            ),
          ],
        ],
      ),
    );
  }
}

String formatChatTime(DateTime? value, AppStrings copy) {
  if (value == null) return '';
  final local = value.toLocal();
  final hour24 = local.hour;
  final hour12 = hour24 % 12 == 0 ? 12 : hour24 % 12;
  final minute = local.minute.toString().padLeft(2, '0');
  final isAr = copy.locale.languageCode == 'ar';
  final suffix = hour24 >= 12 ? (isAr ? 'م' : 'PM') : (isAr ? 'ص' : 'AM');
  return '$hour12:$minute $suffix';
}

class _ReplyQuote extends StatelessWidget {
  const _ReplyQuote({
    required this.text,
    required this.textColor,
    required this.isMine,
    this.onTap,
  });

  final String text;
  final Color textColor;
  final bool isMine;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final quote = Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      decoration: BoxDecoration(
        color: textColor.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(6),
        border: Border(
          left: isMine
              ? BorderSide.none
              : BorderSide(color: textColor.withValues(alpha: 0.55), width: 3),
          right: isMine
              ? BorderSide(color: textColor.withValues(alpha: 0.55), width: 3)
              : BorderSide.none,
        ),
      ),
      child: Text(
        text,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: textColor.withValues(alpha: 0.85),
          fontSize: 12.5,
          height: 1.3,
        ),
      ),
    );
    if (onTap == null) return quote;
    // The quote is a link to the original message, so it needs a hover/press
    // affordance and a semantics label — otherwise it reads as decoration.
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: Semantics(
        button: true,
        label: AppStrings.of(context).pick(
          'Go to replied message',
          'الانتقال إلى الرسالة الأصلية',
        ),
        child: InkWell(
          key: const Key('reply-quote-jump'),
          onTap: onTap,
          borderRadius: BorderRadius.circular(6),
          child: quote,
        ),
      ),
    );
  }
}

class _ReactionPills extends StatelessWidget {
  const _ReactionPills({required this.reactions});

  final Map<String, int> reactions;

  @override
  Widget build(BuildContext context) {
    final entries = reactions.entries
        .where((e) => e.value > 0)
        .toList(growable: false);
    if (entries.isEmpty) return const SizedBox.shrink();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: entries
          .map(
            (entry) => Padding(
              padding: const EdgeInsetsDirectional.only(end: 4),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: const Color(0xE61A1A1E),
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.12),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  child: Text(
                    '${entry.key}${entry.value > 1 ? ' ${entry.value}' : ''}',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      height: 1.1,
                    ),
                  ),
                ),
              ),
            ),
          )
          .toList(growable: false),
    );
  }
}

class _DeletedBubble extends StatelessWidget {
  const _DeletedBubble({
    required this.message,
    required this.isMine,
    required this.contrast,
    required this.maxWidth,
    required this.label,
    required this.onLongPress,
  });

  final ChatMessage message;
  final bool isMine;
  final ChatContrastTheme contrast;
  final double maxWidth;
  final String label;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final textColor = (isMine ? contrast.outgoingText : contrast.incomingText)
        .withValues(alpha: 0.65);
    return Align(
      alignment: isMine
          ? AlignmentDirectional.centerEnd
          : AlignmentDirectional.centerStart,
      child: GestureDetector(
        onLongPress: onLongPress,
        child: Container(
          key: ValueKey<String>('message-${message.id}'),
          constraints: BoxConstraints(maxWidth: maxWidth),
          margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: (isMine ? contrast.outgoingBubble : contrast.incomingBubble)
                .withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: textColor,
              fontStyle: FontStyle.italic,
              fontSize: 12.5,
            ),
          ),
        ),
      ),
    );
  }
}

class _MessageContent extends StatelessWidget {
  const _MessageContent({
    required this.message,
    required this.textColor,
    required this.maxWidth,
    required this.onMediaTap,
    this.onStickerTap,
    this.onAudioTap,
    this.mediaHost,
    this.onRetryMedia,
  });

  final ChatMessage message;
  final Color textColor;
  final double maxWidth;
  final VoidCallback? onMediaTap;
  final VoidCallback? onStickerTap;
  final VoidCallback? onAudioTap;
  final ChatMediaUploadHost? mediaHost;
  final ValueChanged<ChatMessage>? onRetryMedia;

  @override
  Widget build(BuildContext context) {
    final copy = AppStrings.of(context);
    if (message.isCatalogSticker) {
      return InkWell(
        key: const Key('sticker-tap-target'),
        onTap: onStickerTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(2),
          child: StickerMark(stickerKey: message.stickerKey ?? '', size: 112),
        ),
      );
    }
    if (message.type == ChatMessageType.audio) {
      return _VoiceBubble(
        message: message,
        textColor: textColor,
        onTap: onAudioTap,
        label: copy.voiceMessage,
      );
    }
    if (message.type == ChatMessageType.file) {
      return _FileAttachmentTile(
        message: message,
        textColor: textColor,
        onTap: onMediaTap,
        onRetry: onRetryMedia == null ? null : () => onRetryMedia!(message),
      );
    }
    if (message.type == ChatMessageType.sticker) {
      return InkWell(
        key: const Key('sticker-tap-target'),
        onTap: onStickerTap,
        borderRadius: BorderRadius.circular(12),
        child: SizedBox(
          width: 140,
          height: 140,
          child: _OptimisticMediaFrame(
            message: message,
            mediaHost: mediaHost,
            onRetryMedia: onRetryMedia,
            fit: BoxFit.contain,
          ),
        ),
      );
    }
    if (message.type == ChatMessageType.image ||
        message.type == ChatMessageType.video ||
        message.type == ChatMessageType.gif) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _ChatMediaTile(
            message: message,
            maxWidth: maxWidth,
            onTap: onMediaTap,
            mediaHost: mediaHost,
            onRetryMedia: onRetryMedia,
          ),
          if ((message.text ?? '').trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            FormattedChatText(text: message.text!, color: textColor),
          ],
        ],
      );
    }
    return FormattedChatText(
      text: message.text?.trim().isNotEmpty == true ? message.text! : '',
      color: textColor,
    );
  }
}

class _FileAttachmentTile extends StatelessWidget {
  const _FileAttachmentTile({
    required this.message,
    required this.textColor,
    required this.onTap,
    required this.onRetry,
  });

  final ChatMessage message;
  final Color textColor;
  final VoidCallback? onTap;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final pending = message.sendState == ChatSendState.pending;
    final failed = message.sendState == ChatSendState.failed;
    final fileName = (message.text ?? '').trim().isEmpty
        ? 'Document'
        : message.text!.trim();
    return InkWell(
      key: Key('chat-file-${message.id}'),
      onTap: pending || failed ? null : onTap,
      borderRadius: BorderRadius.circular(12),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 190, maxWidth: 280),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                width: 42,
                height: 48,
                decoration: BoxDecoration(
                  color: textColor.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  fileName.toLowerCase().endsWith('.pdf')
                      ? Icons.picture_as_pdf_rounded
                      : Icons.description_outlined,
                  color: textColor,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      fileName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: textColor,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      pending
                          ? 'Uploading…'
                          : failed
                              ? 'Upload failed'
                              : fileName.toLowerCase().endsWith('.pdf')
                                  ? 'PDF document'
                                  : 'Text document',
                      style: TextStyle(
                        color: textColor.withValues(alpha: 0.70),
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              if (pending)
                SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: textColor,
                  ),
                )
              else if (failed && onRetry != null)
                IconButton(
                  tooltip: 'Retry upload',
                  onPressed: onRetry,
                  icon: Icon(Icons.refresh_rounded, color: textColor),
                )
              else
                Icon(Icons.download_rounded, color: textColor, size: 20),
            ],
          ),
        ),
      ),
    );
  }
}

class _VoiceBubble extends StatefulWidget {
  const _VoiceBubble({
    required this.message,
    required this.textColor,
    required this.onTap,
    required this.label,
  });

  final ChatMessage message;
  final Color textColor;
  final VoidCallback? onTap;
  final String label;

  @override
  State<_VoiceBubble> createState() => _VoiceBubbleState();
}

class _VoiceBubbleState extends State<_VoiceBubble> {
  var _playing = false;
  var _speed = 1.0;
  final AudioPlayer _fallbackPlayer = AudioPlayer();
  late final StreamSubscription<void> _completionSubscription;

  @override
  void initState() {
    super.initState();
    _completionSubscription = _fallbackPlayer.onPlayerComplete.listen((_) {
      if (mounted) setState(() => _playing = false);
    });
  }

  final _levels = List<double>.generate(
    28,
    (i) => 0.25 + math.sin(i * 0.55).abs() * 0.75,
  );

  @override
  void dispose() {
    unawaited(_completionSubscription.cancel());
    unawaited(_fallbackPlayer.dispose());
    super.dispose();
  }

  Future<void> _handleTap() async {
    if (widget.onTap != null) {
      setState(() => _playing = !_playing);
      widget.onTap!.call();
      return;
    }
    if (_playing) {
      await _fallbackPlayer.pause();
      if (mounted) setState(() => _playing = false);
      return;
    }
    final reference = widget.message.mediaUrl;
    if (reference == null) return;
    final url = await resolveMediaDownloadUrl(reference);
    if (url == null) return;
    try {
      await _fallbackPlayer.play(UrlSource(url));
      if (mounted) setState(() => _playing = true);
    } on Object {
      if (mounted) setState(() => _playing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final active = _playing ? const Color(0xFF53BDEB) : widget.textColor;
    return InkWell(
      onTap: _handleTap,
      child: SizedBox(
        width: 220,
        child: Row(
          children: <Widget>[
            CircleAvatar(
              radius: 16,
              backgroundColor: active.withValues(alpha: 0.18),
              child: Icon(
                _playing ? Icons.pause : Icons.play_arrow,
                color: active,
                size: 20,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  SizedBox(
                    height: 28,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: <Widget>[
                        for (final level in _levels)
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 0.8,
                              ),
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 120),
                                height: 6 + level * (_playing ? 20 : 14),
                                decoration: BoxDecoration(
                                  color: active.withValues(
                                    alpha: _playing ? 0.95 : 0.55,
                                  ),
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    widget.label,
                    style: TextStyle(
                      color: widget.textColor.withValues(alpha: 0.7),
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            InkWell(
              onTap: () {
                setState(() {
                  _speed = _speed == 1
                      ? 1.5
                      : _speed == 1.5
                      ? 2
                      : 1;
                });
              },
              child: Text(
                _speed == 1
                    ? '1x'
                    : _speed == 1.5
                    ? '1.5x'
                    : '2x',
                style: TextStyle(
                  color: active,
                  fontWeight: FontWeight.w800,
                  fontSize: 12,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Supports *bold*, _italic_, ~strike~, `code`.
class FormattedChatText extends StatelessWidget {
  const FormattedChatText({required this.text, required this.color, super.key});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Text.rich(
      TextSpan(children: _parse(text, color)),
      style: TextStyle(color: color, fontSize: 15.5, height: 1.35),
    );
  }

  static List<InlineSpan> _parse(String input, Color color) {
    final pattern = RegExp(r'(\*[^*\n]+\*|_[^_\n]+_|~[^~\n]+~|`[^`\n]+`)');
    final spans = <InlineSpan>[];
    var start = 0;
    for (final match in pattern.allMatches(input)) {
      if (match.start > start) {
        spans.add(TextSpan(text: input.substring(start, match.start)));
      }
      final token = match.group(0)!;
      if (token.startsWith('*')) {
        spans.add(
          TextSpan(
            text: token.substring(1, token.length - 1),
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        );
      } else if (token.startsWith('_')) {
        spans.add(
          TextSpan(
            text: token.substring(1, token.length - 1),
            style: const TextStyle(fontStyle: FontStyle.italic),
          ),
        );
      } else if (token.startsWith('~')) {
        spans.add(
          TextSpan(
            text: token.substring(1, token.length - 1),
            style: const TextStyle(decoration: TextDecoration.lineThrough),
          ),
        );
      } else {
        spans.add(
          TextSpan(
            text: token.substring(1, token.length - 1),
            style: TextStyle(
              fontFamily: 'monospace',
              backgroundColor: color.withValues(alpha: 0.12),
            ),
          ),
        );
      }
      start = match.end;
    }
    if (start < input.length) {
      spans.add(TextSpan(text: input.substring(start)));
    }
    if (spans.isEmpty) spans.add(TextSpan(text: input));
    return spans;
  }
}

class _SystemChip extends StatelessWidget {
  const _SystemChip({required this.message, required this.contrast});

  final ChatMessage message;
  final ChatContrastTheme contrast;

  @override
  Widget build(BuildContext context) {
    final copy = AppStrings.of(context);
    final label = (message.text ?? '').trim().isNotEmpty
        ? message.text!
        : copy.groupUpdate;
    return ChatDateDivider(label: label);
  }
}

class _LongPress500 extends StatelessWidget {
  const _LongPress500({required this.onLongPress, required this.child});

  final VoidCallback onLongPress;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return RawGestureDetector(
      behavior: HitTestBehavior.deferToChild,
      gestures: <Type, GestureRecognizerFactory>{
        LongPressGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
              () => LongPressGestureRecognizer(
                duration: const Duration(milliseconds: 500),
              ),
              (instance) {
                instance.onLongPress = onLongPress;
              },
            ),
      },
      child: child,
    );
  }
}

class _SwipeReplyDetector extends StatelessWidget {
  const _SwipeReplyDetector({
    required this.enabled,
    required this.onSwipeReply,
    required this.child,
  });

  final bool enabled;
  final VoidCallback? onSwipeReply;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    return GestureDetector(
      behavior: HitTestBehavior.deferToChild,
      onHorizontalDragEnd: (details) {
        final v = details.primaryVelocity ?? 0;
        if (v.abs() >= 800) {
          onSwipeReply?.call();
        }
      },
      child: child,
    );
  }
}

/// Raster/stream frame inside a chat bubble, sized from the media's real
/// intrinsic dimensions.
///
/// Two problems this resolves, both reported as "the image at the bottom looks
/// blurry and cramped":
///
/// * **A hardcoded 4:3 box** cropped every photo to the same frame, so a 9:16
///   screenshot was cut off and a panorama was shrunk to a sliver. The box now
///   follows `mediaAspectRatio` (measured from the file header on send, and
///   reconciled with the server-measured value once processing finishes).
/// * **No decode budget.** The frame handed its loader no logical size, so
///   `AppImageLoader` could not pick a `cacheWidth` and decoded the full sensor
///   image into a ~250px box — soft on screen and enormous in the image cache.
///   Passing the resolved size lets it decode at physical-pixel resolution.
///
/// The size is pure arithmetic on values already in hand, so there is no
/// [LayoutBuilder] and no intrinsic pass: the box is correct on the very first
/// layout, which is what stops the list from jumping when a message arrives.
class _ChatMediaTile extends StatelessWidget {
  const _ChatMediaTile({
    required this.message,
    required this.maxWidth,
    required this.onTap,
    this.mediaHost,
    this.onRetryMedia,
  });

  /// Tallest a frame may render, so a 9:16 photo does not dominate the screen.
  static const double maxFrameHeight = 420;

  /// Shortest a frame may render, so a wide panorama stays legible.
  static const double minFrameHeight = 132;

  final ChatMessage message;
  final double maxWidth;
  final VoidCallback? onTap;
  final ChatMediaUploadHost? mediaHost;
  final ValueChanged<ChatMessage>? onRetryMedia;

  @override
  Widget build(BuildContext context) {
    final available = maxWidth.isFinite && maxWidth > 0
        ? maxWidth
        : MediaQuery.sizeOf(context).width *
              ChatMessageBubble.maxWidthFraction;
    // Clamp the ratio so a corrupt 1x4000 dimension cannot collapse the frame.
    final ratio = message.hasMediaSize
        ? message.mediaAspectRatio.clamp(0.2, 5.0)
        : 4 / 3;

    var width = available;
    var height = width / ratio;
    if (height > maxFrameHeight) {
      height = maxFrameHeight;
      width = math.min(available, height * ratio);
    } else if (height < minFrameHeight) {
      height = minFrameHeight;
      width = math.min(available, height * ratio);
    }

    final isVideo = message.type == ChatMessageType.video;
    return InkWell(
      key: ValueKey<String>('media-${message.id}'),
      onTap: onTap,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: SizedBox(
          width: width,
          height: height,
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              _OptimisticMediaFrame(
                message: message,
                mediaHost: mediaHost,
                onRetryMedia: onRetryMedia,
                fit: BoxFit.cover,
                width: width,
                height: height,
              ),
              if (isVideo)
                const Center(
                  child: CircleAvatar(
                    radius: 22,
                    backgroundColor: Color(0x99000000),
                    child: Icon(
                      Icons.play_arrow_rounded,
                      color: Colors.white,
                      size: 28,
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

/// Local preview + per-message upload overlay. Progress ticks use
/// [ValueListenableBuilder] only — never rebuild the chat page.
class _OptimisticMediaFrame extends StatelessWidget {
  const _OptimisticMediaFrame({
    required this.message,
    this.mediaHost,
    this.onRetryMedia,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
  });

  final ChatMessage message;

  /// Injected by the owning screen. Absent means "this conversation has no
  /// upload surface here" (e.g. the long-press preview card), and the frame
  /// then renders without progress rather than guessing a provider.
  final ChatMediaUploadHost? mediaHost;
  final ValueChanged<ChatMessage>? onRetryMedia;
  final BoxFit fit;

  /// Resolved render box, forwarded to the loader as the decode budget.
  final double? width;
  final double? height;

  @override
  Widget build(BuildContext context) {
    final thumbnail = message.thumbnailUrl?.trim();
    final mediaReference = message.mediaUrl?.trim();
    final remote = mediaReference != null && mediaReference.isNotEmpty
        ? mediaReference
        : (thumbnail != null && thumbnail.isNotEmpty ? thumbnail : null);
    final thumbnailReference = thumbnail != null &&
            thumbnail.isNotEmpty &&
            thumbnail != remote
        ? thumbnail
        : null;
    final local = mediaHost?.localPreviewBytes(message.id);
    final isVideo = message.type == ChatMessageType.video;
    // Video bytes are not a displayable raster; keep a solid placeholder.
    final Uint8List? preview = (!isVideo && local != null && local.isNotEmpty)
        ? local
        : null;

    final Widget media;
    if (remote != null) {
      media = AppImageLoader(
        imageUrl: remote,
        thumbnailUrl: thumbnailReference,
        fit: fit,
        // Giving the loader the resolved box is what enables decode sizing: it
        // turns a 4000x3000 sensor image into a ~250px raster instead of ~48 MB.
        width: width,
        height: height,
        placeholder: preview != null
            ? Image.memory(
                preview,
                fit: fit,
                width: width,
                height: height,
                gaplessPlayback: true,
              )
            : null,
        errorWidget: preview != null
            ? Image.memory(
                preview,
                fit: fit,
                width: width,
                height: height,
                gaplessPlayback: true,
              )
            : ColoredBox(
                color: const Color(0xFF1A1A22),
                child: Icon(
                  isVideo
                      ? Icons.videocam_outlined
                      : Icons.broken_image_outlined,
                  color: Colors.white54,
                ),
              ),
      );
    } else if (preview != null) {
      media = Image.memory(
        preview,
        fit: fit,
        width: width,
        height: height,
        gaplessPlayback: true,
      );
    } else {
      media = ColoredBox(
        color: const Color(0xFF1A1A22),
        child: Icon(
          isVideo ? Icons.videocam_outlined : Icons.image_outlined,
          color: Colors.white54,
        ),
      );
    }

    final listenable = mediaHost?.uploadUiListenable(message.id);
    if (listenable == null && message.sendState != ChatSendState.failed) {
      return media;
    }

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        media,
        if (listenable != null)
          ValueListenableBuilder<MediaUploadUiState>(
            valueListenable: listenable,
            builder: (context, ui, _) => _MediaUploadOverlay(state: ui),
          ),
        if (message.sendState == ChatSendState.failed)
          _MediaRetryOverlay(message: message, onRetry: onRetryMedia),
      ],
    );
  }
}

class _MediaRetryOverlay extends StatelessWidget {
  const _MediaRetryOverlay({required this.message, this.onRetry});

  final ChatMessage message;
  final ValueChanged<ChatMessage>? onRetry;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: const Color(0xAA1A1A22),
      child: Center(
        child: TextButton.icon(
          key: const Key('media-retry'),
          onPressed: () => onRetry?.call(message),
          icon: const Icon(Icons.refresh, color: Colors.white),
          label: Text(
            AppStrings.of(context).pick('Try again', 'إعادة المحاولة'),
            style: const TextStyle(color: Colors.white),
          ),
          style: TextButton.styleFrom(
            backgroundColor: Colors.black54,
            foregroundColor: Colors.white,
          ),
        ),
      ),
    );
  }
}

class _MediaUploadOverlay extends StatelessWidget {
  const _MediaUploadOverlay({required this.state});

  final MediaUploadUiState state;

  @override
  Widget build(BuildContext context) {
    final copy = AppStrings.of(context);
    final uploading = state.phase == MediaUploadPhase.uploading;
    final label = uploading
        ? copy.pick('Uploading…', 'جارٍ الرفع…')
        : copy.pick('Processing…', 'جارٍ المعالجة…');
    return ColoredBox(
      color: const Color(0x66000000),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            SizedBox(
              width: 36,
              height: 36,
              child: CircularProgressIndicator(
                value: uploading ? state.progress.clamp(0.0, 1.0) : null,
                strokeWidth: 3,
                color: Colors.white,
                backgroundColor: Colors.white24,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
