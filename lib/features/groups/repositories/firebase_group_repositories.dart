import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

import '../../../core/api/core_read_worker_client.dart';
import '../../../core/errors/failure.dart';
import '../../../core/errors/firebase_failure_mapper.dart';
import '../../../core/errors/result.dart';
import '../../../core/errors/retry.dart';
import '../models/group_authority.dart';
import '../models/group_models.dart';
import 'group_members_repository.dart';
import 'group_repository.dart';
import 'group_worker_client.dart';
import 'roleplay_repository.dart';


/// Matches the Anime Hub canonical ID with the legacy provider-scoped ID
/// stored by the group catalog. Only the known Jikan/MAL alias is reversible:
/// AniList-native IDs stay namespaced so they cannot collide with MAL IDs.
List<String> animeGroupLookupIds(String animeId) {
  final id = animeId.trim();
  if (id.isEmpty) return const <String>[];
  final ids = <String>{id};
  if (id.startsWith('jikan:')) {
    final malId = id.substring('jikan:'.length);
    if (int.tryParse(malId) case final parsed? when parsed > 0) {
      ids.add(malId);
    }
  } else if (!id.startsWith('anilist:')) {
    final malId = int.tryParse(id);
    if (malId != null && malId > 0) ids.add('jikan:$id');
  }
  return List<String>.unmodifiable(ids);
}

final class FirebaseGroupRepository
    implements
        GroupRepository,
        AnimeLinkedGroupRepository,
        GroupEntitlementsRepository {
  FirebaseGroupRepository({
    FirebaseFirestore? firestore,
    GroupWorkerClient? workerClient,
  }) : _firestoreOverride = firestore,
       _workerClient = workerClient ?? HttpGroupWorkerClient.forFirebase();

  // Resolved lazily so injecting a Worker client in tests never requires a
  // live Firebase app just to construct the repository.
  final FirebaseFirestore? _firestoreOverride;
  FirebaseFirestore get _firestore => _firestoreOverride ?? FirebaseFirestore.instance;
  final GroupWorkerClient _workerClient;

  @override
  Future<Result<Group>> createGroup(GroupDraft draft) =>
      _guard(() => _createGroup(draft));

  Future<Group> _createGroup(GroupDraft draft) async {
    final payload = await _workerClient.post('/groups/create', draft.toMap());
    final group = payload['group'];
    final groupId = payload['groupId'] as String?;
    if (group is! Map || groupId == null || groupId.isEmpty) {
      throw const FormatException('Unexpected group creation response.');
    }
    return Group.fromMap(
      Map<String, dynamic>.from(group),
      id: groupId,
    );
  }

  @override
  Future<Result<GroupEntitlements>> createGroupEntitlements() => _guard(() async {
    final data = await _workerClient.post('/groups/entitlements', const <String, dynamic>{});
    final maxMembers = (data['maxMembers'] as num?)?.toInt();
    return GroupEntitlements(
      maxMembers: maxMembers == null || maxMembers < 2
          ? GroupEntitlements.fallback.maxMembers
          : maxMembers,
      canCreateGroups: data['canCreateGroups'] != false,
    );
  });

  @override
  Future<Result<Group>> getGroup(String groupId) => _guard(() async {
    final snapshot = await _firestore.collection('groups').doc(groupId).get();
    if (!snapshot.exists || snapshot.data() == null) {
      throw StateError('Group not found.');
    }
    return Group.fromMap(snapshot.data()!, id: snapshot.id);
  });

  @override
  Future<Result<GroupMember?>> getMembership(String groupId, String userId) =>
      _guard(() async {
        final snapshot = await _firestore
            .collection('groups')
            .doc(groupId)
            .collection('members')
            .doc(userId)
            .get();
        if (!snapshot.exists || snapshot.data() == null) return null;
        final member = GroupMember.fromMap(snapshot.data()!, uid: userId);
        final roleSnap = await _firestore
            .collection('groups')
            .doc(groupId)
            .collection('roles')
            .doc(member.roleDocumentId)
            .get();
        if (!roleSnap.exists || roleSnap.data() == null) return member;
        final definition = GroupRoleDefinition.fromMap(
          roleSnap.data()!,
          id: roleSnap.id,
        );
        return member.withEffectivePermissions(definition.permissions);
      });

  @override
  Future<Result<List<Group>>> searchGroups(String query) => _guard(() async {
    final snapshot = await _firestore
        .collection('groups')
        .where('isSearchable', isEqualTo: true)
        .limit(50)
        .get();
    final normalized = query.trim().toLowerCase();
    return snapshot.docs
        .map((doc) => Group.fromMap(doc.data(), id: doc.id))
        .where(
          (group) =>
              normalized.isEmpty ||
              group.name.toLowerCase().contains(normalized) ||
              group.description.toLowerCase().contains(normalized),
        )
        .toList(growable: false);
  });

  @override
  Future<Result<List<Group>>> listGroupsByAnime(
    String animeId, {
    int limit = 20,
  }) => _guard(() async {
    final id = animeId.trim();
    if (id.isEmpty) return const <Group>[];
    final snapshot = await _firestore
        .collection('groups')
        .where('animeId', whereIn: animeGroupLookupIds(id))
        .limit(limit)
        .get();
    return snapshot.docs
        .map((doc) => Group.fromMap(doc.data(), id: doc.id))
        .toList(growable: false);
  });

  @override
  Future<Result<List<Group>>> listJoinedGroups(String userId) => _guard(() async {
    final snapshot = await _firestore
        .collectionGroup('members')
        .where('uid', isEqualTo: userId)
        .limit(50)
        .get();
    return _groupsFromMemberships(snapshot);
  });

  @override
  Stream<Result<List<Group>>> watchJoinedGroups(String userId) => _firestore
      .collectionGroup('members')
      .where('uid', isEqualTo: userId)
      .limit(50)
      .snapshots()
      .asyncMap((snapshot) async {
        try {
          return Success(await _groupsFromMemberships(snapshot));
        } on Object catch (error) {
          return FailureResult<List<Group>>(_groupFailure(error));
        }
      });

  Future<List<Group>> _groupsFromMemberships(
    QuerySnapshot<Map<String, dynamic>> snapshot,
  ) async {
    final lastReadByGroup = <String, DateTime?>{};
    for (final doc in snapshot.docs) {
      final groupId = doc.reference.parent.parent?.id;
      if (groupId == null) continue;
      lastReadByGroup[groupId] = _memberDate(doc.data()['lastReadAt']);
    }
    if (lastReadByGroup.isEmpty) return const <Group>[];
    final snaps = await Future.wait(
      lastReadByGroup.keys.map((id) => _firestore.collection('groups').doc(id).get()),
    );
    return snaps
        .where((snap) => snap.exists && snap.data() != null)
        .map(
          (snap) => Group.fromMap(
            snap.data()!,
            id: snap.id,
            viewerLastReadAt: lastReadByGroup[snap.id],
          ),
        )
        .toList(growable: false);
  }

  @override
  Future<Result<void>> joinGroup({
    required String groupId,
    String? inviteId,
    GroupJoinPayload? join,
  }) => _guard(() async {
    await _callVoid('joinGroup', <String, dynamic>{
      'groupId': groupId,
      'inviteId': ?inviteId,
      ...?join?.toMap(),
    });
  });

  @override
  Future<Result<void>> requestToJoin({
    required String groupId,
    GroupJoinPayload? join,
  }) => _guard(() async {
    await _callVoid('requestToJoin', <String, dynamic>{
      'groupId': groupId,
      ...?join?.toMap(),
    });
  });

  @override
  Future<Result<bool>> isBanned({
    required String groupId,
    required String userId,
  }) => _guard(() async {
    final snapshot = await _firestore
        .collection('groups')
        .doc(groupId)
        .collection('bans')
        .doc(userId)
        .get();
    return snapshot.exists;
  });

  @override
  Future<Result<bool>> hasPendingRequest({
    required String groupId,
    required String userId,
  }) => _guard(() async {
    final snapshot = await _firestore
        .collection('groups')
        .doc(groupId)
        .collection('requests')
        .doc(userId)
        .get();
    return snapshot.exists && snapshot.data()?['status'] == 'pending';
  });

  @override
  Future<Result<List<RoleplayCharacter>>> reservedCharacters(String groupId) =>
      _guard(() async {
        final data = await _workerClient.post(
          '/callables/reservedGroupCharacters',
          <String, dynamic>{'groupId': groupId},
        );
        final keys = (data['reservedKeys'] as List<Object?>? ?? const <Object?>[])
            .whereType<String>()
            .where((key) => key.isNotEmpty)
            .toSet();
        return keys
            .map(
              (key) => RoleplayCharacter(
                key: key,
                name: '',
                avatarUrl: '',
                reserved: true,
              ),
            )
            .toList(growable: false);
      });

  @override
  Future<Result<void>> leaveGroup(String groupId) => _guard(() async {
    await _callVoid('leaveGroup', <String, dynamic>{'groupId': groupId});
  });

  @override
  Future<Result<void>> disbandGroup(String groupId) => _guard(() async {
    await _callVoid('disbandGroup', <String, dynamic>{
      'groupId': groupId,
      'mode': 'disband',
      'farewellMessage': '',
    });
  });

  @override
  Future<Result<void>> updateGroupSettings({
    required String groupId,
    required GroupSettingsUpdate settings,
  }) => _guard(() async {
    await _callVoid('updateGroupSettings', settings.toMap(groupId: groupId));
  });

  @override
  Future<Result<void>> promoteGroup(String groupId) => _guard(() async {
    await _callVoid('promoteGroup', <String, dynamic>{'groupId': groupId});
  });

  Future<void> _callVoid(String name, Map<String, dynamic> data) async {
    await _workerClient.post('/callables/$name', data);
  }

  Future<Result<T>> _guard<T>(Future<T> Function() action) async {
    try {
      return Success<T>(await runWithRetry(action, mapError: _groupFailure));
    } on Object catch (error) {
      return FailureResult<T>(_groupFailure(error));
    }
  }
}

final class FirebaseGroupMembersRepository implements GroupMembersRepository {
  FirebaseGroupMembersRepository({
    FirebaseFirestore? firestore,
    GroupWorkerClient? workerClient,
  }) : _firestoreOverride = firestore,
       _workerClient = workerClient ?? HttpGroupWorkerClient.forFirebase();

  // Lazy like FirebaseGroupRepository: injecting a Worker client in tests
  // must not require a live Firebase app just to construct the repository.
  final FirebaseFirestore? _firestoreOverride;
  FirebaseFirestore get _firestore => _firestoreOverride ?? FirebaseFirestore.instance;
  final GroupWorkerClient _workerClient;

  @override
  Future<Result<List<GroupMember>>> getMembers(
    String groupId, {
    int limit = 25,
    String? afterUid,
  }) => _guard(() async {
    var query = _firestore
        .collection('groups')
        .doc(groupId)
        .collection('members')
        .orderBy(FieldPath.documentId)
        .limit(limit);
    if (afterUid != null) query = query.startAfter(<dynamic>[afterUid]);
    final snapshot = await query.get();
    final members = snapshot.docs
        .map((doc) => GroupMember.fromMap(doc.data(), uid: doc.id))
        .toList(growable: false);
    return _hydrateMemberProfiles(members);
  });

  Future<List<GroupMember>> _hydrateMemberProfiles(
    List<GroupMember> members,
  ) async {
    if (members.isEmpty) return members;
    final hydrated = <GroupMember>[];
    for (var i = 0; i < members.length; i += 10) {
      final chunk = members.sublist(
        i,
        i + 10 > members.length ? members.length : i + 10,
      );
      // Display data for other users lives in public_profiles. Reading
      // users/{uid} is restricted to the owner by firestore.rules, so this
      // used to fail with permission-denied for every member except the
      // viewer and left the member list without names/avatars.
      final docs = await Future.wait(
        chunk.map(
          (member) => _firestore
              .collection('public_profiles')
              .doc(member.uid)
              .get(),
        ),
      );
      for (var j = 0; j < chunk.length; j++) {
        final data = docs[j].data();
        if (data == null) {
          hydrated.add(chunk[j]);
          continue;
        }
        hydrated.add(
          chunk[j].withProfile(
            displayName: data['displayName'] as String?,
            username: data['username'] as String?,
            avatarUrl: data['avatarUrl'] as String?,
          ),
        );
      }
    }
    return hydrated;
  }

  @override
  Future<Result<List<JoinRequest>>> getJoinRequests(String groupId) =>
      _guard(() async {
        final snapshot = await _firestore
            .collection('groups')
            .doc(groupId)
            .collection('requests')
            .where('status', isEqualTo: 'pending')
            .get();
        return snapshot.docs
            .map((doc) => JoinRequest.fromMap(doc.data(), uid: doc.id))
            .toList(growable: false);
      });

  @override
  Future<Result<List<GroupRoleDefinition>>> getRoles(String groupId) =>
      _guard(() async {
        final snapshot = await _firestore
            .collection('groups')
            .doc(groupId)
            .collection('roles')
            .orderBy('position', descending: true)
            .get();
        return snapshot.docs
            .map((doc) => GroupRoleDefinition.fromMap(doc.data(), id: doc.id))
            .toList(growable: false);
      });

  @override
  Future<Result<String>> createInvite({
    required String groupId,
    required String toUid,
  }) => _guard(() async {
    final data = await _workerClient.post(
      '/callables/createGroupInvite',
      <String, dynamic>{'groupId': groupId, 'toUid': toUid},
    );
    return data['inviteId'] as String;
  });

  @override
  Future<Result<void>> updateRolePermissions({
    required String groupId,
    required PubgetRank role,
    required Set<GroupPermission> permissions,
  }) => _guard(
    () => _call('updateRolePermissions', <String, dynamic>{
      'groupId': groupId,
      'role': pubgetRankStorageId(role),
      'permissions': permissions
          .map((permission) => permission.name)
          .toList(growable: false),
    }),
  );

  Future<void> _call(String name, Map<String, dynamic> data) async {
    await _workerClient.post('/callables/$name', data);
  }

  @override
  Future<Result<void>> changeRole({
    required String groupId,
    required String uid,
    required PubgetRank role,
  }) => _guard(
    () => _call('changeRole', {
      'groupId': groupId,
      'uid': uid,
      'role': pubgetRankStorageId(role),
    }),
  );

  @override
  Future<Result<void>> kickMember({
    required String groupId,
    required String uid,
  }) => _guard(() => _call('kickMember', {'groupId': groupId, 'uid': uid}));

  @override
  Future<Result<void>> banMember({
    required String groupId,
    required String uid,
  }) => _guard(() => _call('banMember', {'groupId': groupId, 'uid': uid}));

  @override
  Future<Result<String>> prepareOwnershipTransfer({
    required String groupId,
    required String uid,
  }) => _guard(() async {
    final data = await _workerClient.post(
      '/callables/prepareOwnershipTransfer',
      <String, dynamic>{'groupId': groupId, 'uid': uid},
    );
    return data['confirmationToken'] as String;
  });

  @override
  Future<Result<void>> transferOwnership({
    required String groupId,
    required String uid,
    required String confirmationToken,
  }) => _guard(
    () => _call('transferOwnership', {
      'groupId': groupId,
      'uid': uid,
      'confirmationToken': confirmationToken,
    }),
  );

  @override
  Future<Result<void>> acceptJoinRequest({
    required String groupId,
    required String uid,
  }) => _guard(
    () => _call('acceptJoinRequest', {'groupId': groupId, 'uid': uid}),
  );

  @override
  Future<Result<void>> rejectJoinRequest({
    required String groupId,
    required String uid,
  }) => _guard(
    () => _call('rejectJoinRequest', {'groupId': groupId, 'uid': uid}),
  );

  @override
  Future<Result<List<GroupBan>>> getBans(String groupId) => _guard(() async {
    final snapshot = await _firestore
        .collection('groups')
        .doc(groupId)
        .collection('bans')
        .get();
    return snapshot.docs
        .map((doc) => GroupBan.fromMap(doc.data(), uid: doc.id))
        .toList(growable: false);
  });

  @override
  Future<Result<void>> unbanMember({
    required String groupId,
    required String uid,
  }) => _guard(() => _call('unbanMember', {'groupId': groupId, 'uid': uid}));

  @override
  Future<Result<void>> warnMember({
    required String groupId,
    required String uid,
    required String type,
    required String details,
  }) => _guard(
    () => _call('warnMember', {
      'groupId': groupId,
      'uid': uid,
      'type': type,
      'details': details,
    }),
  );

  @override
  Future<Result<List<RankAuditEvent>>> getRankAudit(
    String groupId, {
    String? targetUid,
    int limit = 40,
  }) => _guard(() async {
    final snapshot = await _firestore
        .collection('groups')
        .doc(groupId)
        .collection('rankAudit')
        .orderBy('at', descending: true)
        .limit(targetUid == null ? limit : 120)
        .get();
    var events = snapshot.docs
        .map((doc) => RankAuditEvent.fromMap(doc.data(), id: doc.id))
        .toList(growable: false);
    if (targetUid != null && targetUid.trim().isNotEmpty) {
      final id = targetUid.trim();
      events = events
          .where((event) => event.targetUid == id)
          .take(limit)
          .toList(growable: false);
    }
    return events;
  });

  @override
  Future<Result<List<MemberWarningRecord>>> getWarnings(
    String groupId, {
    required String targetUid,
    int limit = 40,
  }) => _guard(() async {
    final snapshot = await _firestore
        .collection('groups')
        .doc(groupId)
        .collection('warnings')
        .orderBy('createdAt', descending: true)
        .limit(120)
        .get();
    return snapshot.docs
        .map((doc) => MemberWarningRecord.fromMap(doc.data(), id: doc.id))
        .where((warning) => warning.targetUid == targetUid)
        .take(limit)
        .toList(growable: false);
  });

  @override
  Future<Result<List<GroupMember>>> lookupInviteCandidates({
    required String query,
    int limit = 12,
  }) => _guard(() async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const <GroupMember>[];
    // users/{uid} is owner-only and users has no list rule, so both the direct
    // lookup and the username query were denied. public_profiles/{uid} and the
    // usernames/{normalized} registry are the client-readable projections.
    final byId = await _firestore
        .collection('public_profiles')
        .doc(trimmed)
        .get();
    if (byId.exists) {
      return <GroupMember>[_inviteCandidate(byId.id, byId.data())];
    }
    final handle = trimmed.startsWith('@') ? trimmed.substring(1) : trimmed;
    final normalized = handle.trim().toLowerCase();
    if (normalized.isEmpty) return const <GroupMember>[];
    final registry = await _firestore
        .collection('usernames')
        .doc(normalized)
        .get();
    final uid = registry.data()?['uid'] as String?;
    if (uid == null || uid.isEmpty) return const <GroupMember>[];
    final profile = await _firestore
        .collection('public_profiles')
        .doc(uid)
        .get();
    if (!profile.exists) return const <GroupMember>[];
    return <GroupMember>[_inviteCandidate(uid, profile.data())];
  });

  GroupMember _inviteCandidate(String uid, Map<String, dynamic>? data) {
    return GroupMember(
      uid: uid,
      role: PubgetRank.ronin,
      displayName: data?['displayName'] as String?,
      username: data?['username'] as String?,
      avatarUrl: data?['avatarUrl'] as String?,
    );
  }

  Future<Result<T>> _guard<T>(Future<T> Function() action) async {
    try {
      return Success<T>(await runWithRetry(action, mapError: _groupFailure));
    } on Object catch (error) {
      return FailureResult<T>(_groupFailure(error));
    }
  }
}

final class FirebaseRoleplayRepository implements RoleplayRepository {
  FirebaseRoleplayRepository({
    FirebaseFirestore? firestore,
    GroupWorkerClient? workerClient,
  }) : _firestoreOverride = firestore,
       _workerClient = workerClient ?? HttpGroupWorkerClient.forFirebase();

  final FirebaseFirestore? _firestoreOverride;
  FirebaseFirestore get _firestore => _firestoreOverride ?? FirebaseFirestore.instance;
  final GroupWorkerClient _workerClient;

  @override
  Future<Result<void>> reserveCharacter({
    required String groupId,
    required String characterKey,
    required RoleplayCharacter character,
  }) => _guard(() async {
    await _workerClient.post('/callables/reserveRoleplayCharacter', {
      'groupId': groupId,
      'characterKey': characterKey,
      'character': {'name': character.name, 'avatarUrl': character.avatarUrl},
    });
  });

  @override
  Future<Result<void>> releaseCharacter({
    required String groupId,
    required String characterKey,
  }) => _guard(() async {
    await _workerClient.post('/callables/releaseRoleplayCharacter', {
      'groupId': groupId,
      'characterKey': characterKey,
    });
  });

  @override
  Future<Result<RoleplayGroupContext>> roleplayContext(String groupId) =>
      _guard(() async {
        final group = await _firestore.collection('groups').doc(groupId).get();
        final reserved = await _firestore
            .collection('groups')
            .doc(groupId)
            .collection('characters')
            .get();
        final keys = reserved.docs.map((doc) => doc.id).toSet();
        final snap = group.exists
            ? (group.data() ?? const <String, dynamic>{})
            : const <String, dynamic>{};
        final type = GroupType.values.firstWhere(
          (value) => value.name == snap['type'],
          orElse: () => GroupType.public,
        );
        final uid = FirebaseAuth.instance.currentUser?.uid;
        final member = uid == null
            ? null
            : await _firestore
                .collection('groups')
                .doc(groupId)
                .collection('members')
                .doc(uid)
                .get();
        final rawCharacter = member?.data()?['roleplayCharacter'];
        final currentCharacter = rawCharacter is Map
            ? RoleplayCharacter.fromMap(
                Map<String, dynamic>.from(rawCharacter),
              )
            : null;
        return RoleplayGroupContext(
          type: type,
          animeId: snap['animeId'] as String?,
          reservedKeys: keys,
          currentCharacter: currentCharacter,
        );
      });

  Future<Result<T>> _guard<T>(Future<T> Function() action) async {
    try {
      return Success<T>(await runWithRetry(action, mapError: _groupFailure));
    } on Object catch (error) {
      return FailureResult<T>(_groupFailure(error));
    }
  }
}

DateTime? _memberDate(Object? value) {
  if (value is DateTime) return value;
  if (value is Timestamp) return value.toDate();
  return null;
}

Failure _groupFailure(Object error) {
  if (error is GroupWorkerException) {
    // A backend status never proves the device is offline. Only genuine
    // transport failures (handled below by mapFirebaseFailure) may be shown
    // as a network error — issue #200's false `chat_network` diagnosis.
    return switch (error.statusCode) {
      400 => ValidationError(error.message),
      401 || 403 => PermissionError(error.message),
      404 => NotFoundError(error.message),
      409 => TransactionConflictError(error.message),
      429 => RateLimitedError(error.message),
      >= 500 => UnavailableError(error.message),
      _ => UnknownError(error.message),
    };
  }
  if (error is CoreReadWorkerException) {
    if (error.statusCode == 408) return const TimeoutError();
    if (error.statusCode == 429) return RateLimitedError(error.message);
    return switch (error.code ?? error.message) {
      'unauthenticated' || 'permission-denied' => PermissionError(error.message),
      'not-found' => NotFoundError(error.message),
      'unavailable' => UnavailableError(error.message),
      'resource-exhausted' => RateLimitedError(error.message),
      'failed-precondition' || 'invalid-argument' => ValidationError(error.message),
      'already-exists' => TransactionConflictError(error.message),
      _ => error.statusCode >= 500
          ? UnavailableError(error.message)
          : UnknownError(error.message),
    };
  }
  return mapFirebaseFailure(error);
}
