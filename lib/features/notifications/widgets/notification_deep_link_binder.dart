import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../app/app_route.dart';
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
  final Set<String> _shownForegroundIds = <String>{};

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
    final notificationId = message.data['notificationId'];
    if (notificationId is String && notificationId.isNotEmpty) {
      if (!_shownForegroundIds.add(notificationId)) return;
      if (_shownForegroundIds.length > 100) {
        _shownForegroundIds.remove(_shownForegroundIds.first);
      }
    }
    final target = _target(message);
    // A foreground push for the conversation already on screen is redundant:
    // its realtime message stream is the in-chat notification. Avoid covering
    // the active conversation with a second snackbar.
    if (target != null && _isCurrentDestination(target.path)) return;
    final title = message.notification?.title ?? 'Pubget';
    final body = message.notification?.body ?? 'You have a new notification.';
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

  bool _isCurrentDestination(String path) {
    final delegate = Router.maybeOf(context)?.routerDelegate;
    if (delegate is! AppRouterDelegate) return false;
    final target = AppRouter.routeFromString(path);
    final current = delegate.currentConfiguration;
    if (target is! ParameterizedRoute || current is! ParameterizedRoute) {
      return false;
    }
    return target.path == current.path &&
        mapEquals(target.parameters, current.parameters);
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
