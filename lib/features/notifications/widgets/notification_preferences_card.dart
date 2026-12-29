import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/widgets/pubget_design_system.dart';
import '../../authentication/providers/auth_provider.dart';
import '../providers/notification_provider.dart';

class NotificationPreferencesCard extends StatefulWidget {
  const NotificationPreferencesCard({super.key});

  @override
  State<NotificationPreferencesCard> createState() =>
      _NotificationPreferencesCardState();
}

class _NotificationPreferencesCardState
    extends State<NotificationPreferencesCard> {
  bool _saving = false;
  String? _failure;

  static const Map<String, bool> _defaults = <String, bool>{
    'pushEnabled': true,
    'inAppEnabled': true,
    'groups': true,
    'privateMessages': true,
    'social': true,
    'content': true,
    'events': true,
    'system': true,
  };

  Future<void> _save(String uid, Map<String, bool> current,
      String key, bool value) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _failure = null;
    });
    try {
      if (key == 'pushEnabled' && value) {
        final permission = await context.read<NotificationProvider>().enablePush();
        if (!permission.isSuccess || permission.valueOrNull != true) {
          if (mounted) {
            setState(() => _failure =
                'Push permission was not granted. Check your device notification settings.');
          }
          return;
        }
      }
      final next = <String, bool>{..._defaults, ...current, key: value};
      await FirebaseFirestore.instance.collection('users').doc(uid).update(
        <String, dynamic>{'notificationPreferences': next},
      );
    } on Object {
      if (mounted) {
        setState(() => _failure = 'Could not save notification preferences.');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final uid = context.watch<AuthProvider>().currentUser?.id;
    if (uid == null) return const SizedBox.shrink();
    // Settings can be rendered in isolated widget tests before Firebase is
    // bootstrapped. Do not touch the default Firestore app in that state.
    if (Firebase.apps.isEmpty) return const SizedBox.shrink();
    final reference = FirebaseFirestore.instance.collection('users').doc(uid);
    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: reference.snapshots(),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return PubgetErrorState(
            message: 'Notification settings could not be loaded.',
            onRetry: () => setState(() {}),
          );
        }
        if (!snapshot.hasData) {
          return const PubgetPageLoading(compact: true);
        }
        final raw = snapshot.data?.data()?['notificationPreferences'];
        final preferences = <String, bool>{
          ..._defaults,
          if (raw is Map)
            for (final entry in raw.entries)
              if (entry.key is String &&
                  _defaults.containsKey(entry.key as String) &&
                  entry.value is bool)
                entry.key as String: entry.value as bool,
        };
        Widget toggle(String key, String label, String description) =>
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: Text(label),
              subtitle: Text(description),
              value: preferences[key] ?? true,
              onChanged: _saving
                  ? null
                  : (value) => _save(uid, preferences, key, value),
            );
        return PubgetCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text('Notifications', style: Theme.of(context).textTheme.titleMedium),
              toggle('pushEnabled', 'Push notifications',
                  'Allow notifications to appear on this device.'),
              toggle('inAppEnabled', 'In-app notifications',
                  'Show notifications in your Pubget inbox.'),
              const Divider(),
              Text('Notification types',
                  style: Theme.of(context).textTheme.titleSmall),
              toggle('groups', 'Groups', 'Group activity and membership requests.'),
              toggle('privateMessages', 'Private messages',
                  'New private conversation messages.'),
              toggle('social', 'Social', 'Friend requests and social activity.'),
              toggle('content', 'Content', 'Kirari and Fan Works activity.'),
              toggle('events', 'Events', 'Event updates and results.'),
              toggle('system', 'System', 'Other service and account updates.'),
              if (_saving)
                const LinearProgressIndicator(),
              if (_failure != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(_failure!,
                      style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
            ],
          ),
        );
      },
    );
  }
}
