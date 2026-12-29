import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../app/app_router.dart';
import '../../../core/links/pubget_deep_link.dart';
import '../../edits/providers/edit_upload_manager.dart';

/// Routes FCM taps from foreground, background and terminated app states.
class NotificationDeepLinkBinder extends StatefulWidget {
  const NotificationDeepLinkBinder({
    required this.child,
    this.messaging,
    super.key,
  });

  final Widget child;
  final FirebaseMessaging? messaging;

  @override
  State<NotificationDeepLinkBinder> createState() =>
      _NotificationDeepLinkBinderState();
}

class _NotificationDeepLinkBinderState
    extends State<NotificationDeepLinkBinder> {
  StreamSubscription<RemoteMessage>? _opened;
  StreamSubscription<RemoteMessage>? _foreground;
  var _handledInitial = false;

  @override
  void initState() {
    super.initState();
    final messaging = widget.messaging;
    if (messaging == null) return;
    _opened = FirebaseMessaging.onMessageOpenedApp.listen(_handleMessage);
    _foreground = FirebaseMessaging.onMessage.listen(_showForegroundMessage);
    if (!_handledInitial) {
      _handledInitial = true;
      unawaited(
        messaging.getInitialMessage().then((message) {
          if (message != null) _handleMessage(message);
        }).catchError((Object _) {
          // A messaging startup failure must not interrupt app navigation.
        }),
      );
    }
  }

  PubgetDeepLink? _target(RemoteMessage message) {
    final destination = message.data['destination'];
    final type = message.data['type'];
    if (destination is! String) return null;
    return PubgetDeepLink.parse(
      destination,
      notificationType: type is String ? type : null,
    );
  }

  void _showForegroundMessage(RemoteMessage message) {
    if (!mounted) return;
    final title = message.notification?.title ?? 'Pubget';
    final body = message.notification?.body ?? 'You have a new notification.';
    final target = _target(message);
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text('$title — $body'),
        behavior: SnackBarBehavior.floating,
        action: target == null
            ? null
            : SnackBarAction(
                label: 'Open',
                onPressed: () => _navigate(target),
              ),
      ),
    );
  }

  void _handleMessage(RemoteMessage message) {
    final target = _target(message);
    if (target != null) _navigate(target);
  }

  void _navigate(PubgetDeepLink target) {
    final highlight = target.legacyHighlightId;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (highlight != null && highlight.isNotEmpty) {
        try {
          context.read<EditUploadManager>().setHighlightEditId(highlight);
        } catch (_) {
          // Provider may be unavailable during early boot or in isolated tests.
        }
      }
      // AppRouter's auth guard retains protected targets while login and
      // onboarding complete, then restores the original destination.
      unawaited(AppNavigation.go(context, target.path));
    });
  }

  @override
  void dispose() {
    _opened?.cancel();
    _foreground?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
