import 'package:flutter/foundation.dart';

final class UnreadEngine extends ChangeNotifier {
  int _notifications = 0;
  int _groups = 0;
  int _myGroups = 0;
  int _joinedGroups = 0;
  int _privateChats = 0;
  int _mentions = 0;

  int get notifications => _notifications;

  /// Aggregate unread across every joined group.
  int get groups => _groups;

  /// Unread in groups the viewer founded (the "My Groups" tab).
  int get myGroups => _myGroups;

  /// Unread in groups the viewer joined but did not found (the "Joined" tab).
  int get joinedGroups => _joinedGroups;

  int get privateChats => _privateChats;
  int get mentions => _mentions;
  int get total => notifications + groups + privateChats + mentions;

  void sync({
    int? notifications,
    int? groups,
    int? myGroups,
    int? joinedGroups,
    int? privateChats,
    int? mentions,
  }) {
    final nextNotifications = notifications ?? _notifications;
    final nextGroups = groups ?? _groups;
    final nextMyGroups = myGroups ?? _myGroups;
    final nextJoinedGroups = joinedGroups ?? _joinedGroups;
    final nextPrivate = privateChats ?? _privateChats;
    final nextMentions = mentions ?? _mentions;
    if (nextNotifications == _notifications &&
        nextGroups == _groups &&
        nextMyGroups == _myGroups &&
        nextJoinedGroups == _joinedGroups &&
        nextPrivate == _privateChats &&
        nextMentions == _mentions) {
      return;
    }
    _notifications = nextNotifications.clamp(0, 9999);
    _groups = nextGroups.clamp(0, 9999);
    _myGroups = nextMyGroups.clamp(0, 9999);
    _joinedGroups = nextJoinedGroups.clamp(0, 9999);
    _privateChats = nextPrivate.clamp(0, 9999);
    _mentions = nextMentions.clamp(0, 9999);
    notifyListeners();
  }
}
