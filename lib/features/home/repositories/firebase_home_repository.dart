import 'package:cloud_firestore/cloud_firestore.dart';

import '../../../core/api/core_read_worker_client.dart';
import '../../../core/errors/result.dart';
import '../../groups/models/group_models.dart';
import '../../events/models/event_models.dart';
import '../../fan_works/models/fan_work_models.dart';
import '../../search/search_query.dart';
import '../../social/models/public_profile.dart';
import '../models/home_models.dart';
import 'discovery_errors.dart';
import 'home_repository.dart';

final class FirebaseHomeRepository implements HomeRepository {
  FirebaseHomeRepository({
    FirebaseFirestore? firestore,
    CoreReadWorkerClient? workerClient,
  }) : _firestore = firestore ?? FirebaseFirestore.instance,
       _workerClient = workerClient ?? HttpCoreReadWorkerClient.forFirebase();

  final FirebaseFirestore _firestore;
  final CoreReadWorkerClient _workerClient;

  Query<Map<String, dynamic>> _groups() =>
      _firestore.collection('groups').where('isSearchable', isEqualTo: true);

  Future<Result<List<Group>>> _groupQuery(
    Query<Map<String, dynamic>> query,
  ) async {
    try {
      final snapshot = await query.get();
      return Success(
        snapshot.docs
            .where((doc) => doc.data()['deletionPending'] != true)
            .map((doc) => Group.fromMap(doc.data(), id: doc.id))
            .toList(growable: false),
      );
    } on Object catch (error) {
      return FailureResult(discoveryFailureFrom(error));
    }
  }

  @override
  Future<Result<List<Group>>> getPromotedGroups({
    int limit = 10,
    Group? after,
  }) {
    var query = _groups()
        .where('isPromoted', isEqualTo: true)
        .where('promotionExpiresAt', isGreaterThan: Timestamp.now())
        .orderBy('promotionExpiresAt', descending: true)
        .orderBy(FieldPath.documentId, descending: true);
    if (after != null) {
      query = query.startAfter(<Object?>[after.promotionExpiresAt, after.id]);
    }
    return _groupQuery(query.limit(limit));
  }

  @override
  Future<Result<List<Group>>> getRisingGroups({int limit = 10, Group? after}) {
    var query = _groups()
        .where('risingEligible', isEqualTo: true)
        .orderBy('risingScore', descending: true)
        .orderBy('createdAt', descending: true)
        .orderBy(FieldPath.documentId, descending: true);
    if (after != null) {
      query = query.startAfter(<Object?>[
        after.risingScore,
        after.createdAt,
        after.id,
      ]);
    }
    return _groupQuery(query.limit(limit));
  }

  @override
  Future<Result<List<Group>>> getRecommendedGroups({
    int limit = 10,
    Group? after,
  }) {
    return rankedOrFallback(
      ranked: _recommendedGroupsFromCallable(limit: limit, after: after),
      fallback: () =>
          _recommendedGroupsFromFirestore(limit: limit, after: after),
    );
  }

  Future<Result<List<Group>>> _recommendedGroupsFromCallable({
    int limit = 10,
    Group? after,
  }) async {
    final ranked = await getDiscoveryFeed(
      section: 'recommendedGroups',
      cursor: after?.id,
      limit: limit,
    );
    return ranked.fold(
      onSuccess: (feed) {
        final groups = feed
            .section('recommendedGroups')
            .items
            .map(_groupFromItem)
            .whereType<Group>()
            .toList(growable: false);
        return Success(groups);
      },
      onFailure: FailureResult<List<Group>>.new,
    );
  }

  Future<Result<List<Group>>> _recommendedGroupsFromFirestore({
    int limit = 10,
    Group? after,
  }) {
    var query = _groups()
        .orderBy('createdAt', descending: true)
        .orderBy(FieldPath.documentId, descending: true);
    if (after != null) {
      query = query.startAfter(<Object?>[after.createdAt, after.id]);
    }
    return _groupQuery(query.limit(limit));
  }

  @override
  Future<Result<List<Group>>> getCommunityActivity({
    int limit = 10,
    Group? after,
  }) {
    var query = _groups()
        .orderBy('lastMessageAt', descending: true)
        .orderBy(FieldPath.documentId, descending: true);
    if (after != null) {
      query = query.startAfter(<Object?>[after.lastActivityAt, after.id]);
    }
    return _groupQuery(query.limit(limit));
  }

  @override
  Future<Result<List<PublicProfile>>> getRecommendedPeople({
    required String userId,
    int limit = 10,
    PublicProfile? after,
  }) {
    return rankedOrFallback(
      ranked: _peopleFromCallable(userId: userId, limit: limit, after: after),
      fallback: () =>
          _peopleFromFirestore(userId: userId, limit: limit, after: after),
    );
  }

  Future<Result<List<PublicProfile>>> _peopleFromCallable({
    required String userId,
    int limit = 10,
    PublicProfile? after,
  }) async {
    final ranked = await getDiscoveryFeed(
      section: 'recommendedPeople',
      cursor: after?.uid,
      limit: limit,
    );
    return ranked.fold(
      onSuccess: (feed) {
        final people = feed
            .section('recommendedPeople')
            .items
            .map(_personFromItem)
            .where((person) => person.uid != userId)
            .toList(growable: false);
        return Success(people);
      },
      onFailure: FailureResult<List<PublicProfile>>.new,
    );
  }

  Future<Result<List<PublicProfile>>> _peopleFromFirestore({
    required String userId,
    int limit = 10,
    PublicProfile? after,
  }) async {
    try {
      final snapshot = await _firestore
          .collection('public_profiles')
          .limit(limit + 8)
          .get();
      var people = snapshot.docs
          .map((doc) => PublicProfile.fromMap(doc.data(), uid: doc.id))
          .where((person) => person.uid != userId)
          .toList();
      if (after != null) {
        final index = people.indexWhere((person) => person.uid == after.uid);
        if (index >= 0) {
          people = people.sublist(index + 1);
        }
      }
      return Success(people.take(limit).toList(growable: false));
    } on Object catch (error) {
      return FailureResult(discoveryFailureFrom(error));
    }
  }

  @override
  Future<Result<DiscoveryFeed>> getDiscoveryFeed({
    String? section,
    String? cursor,
    int limit = 8,
  }) async {
    try {
      final data = await _workerClient.post(
        '/core/discovery',
        <String, dynamic>{
          'section': ?section,
          'cursor': ?cursor,
          'limit': limit,
        },
      );
      return Success(DiscoveryFeed.fromMap(data));
    } on Object catch (error) {
      return FailureResult(discoveryFailureFrom(error));
    }
  }

  @override
  Future<Result<DiscoveryFeed>> getHomeSections({
    String? section,
    int limit = 8,
  }) async {
    try {
      final data = await _workerClient.post(
        '/callables/getHomeSections',
        <String, dynamic>{'section': ?section, 'limit': limit},
      );
      return Success(DiscoveryFeed.fromMap(data));
    } on Object catch (error) {
      return FailureResult(discoveryFailureFrom(error));
    }
  }

  @override
  Future<Result<DiscoverySearchResults>> search(String query) async {
    final normalized = SearchQuery.prefix(query);
    if (normalized.length < SearchQuery.minLength) {
      return const Success(DiscoverySearchResults());
    }
    try {
      final end = '$normalized\uf8ff';
      final groupsFuture = _firestore
          .collection('groups')
          .where('isSearchable', isEqualTo: true)
          .where('searchName', isGreaterThanOrEqualTo: normalized)
          .where('searchName', isLessThanOrEqualTo: end)
          .limit(20)
          .get();
      final peopleFuture = _firestore
          .collection('public_profiles')
          .where('username', isGreaterThanOrEqualTo: normalized)
          .where('username', isLessThanOrEqualTo: end)
          .limit(20)
          .get();
      final eventsFuture = _firestore
          .collection('events')
          .where('status', whereIn: <String>['ACTIVE', 'ENDED'])
          .where('searchName', isGreaterThanOrEqualTo: normalized)
          .where('searchName', isLessThanOrEqualTo: end)
          .limit(20)
          .get();
      final fanWorksFuture = _firestore
          .collection('fanWorks')
          .where('status', isEqualTo: 'published')
          .where('moderationStatus', isEqualTo: 'approved')
          .where('searchTitle', isGreaterThanOrEqualTo: normalized)
          .where('searchTitle', isLessThanOrEqualTo: end)
          .limit(20)
          .get();
      final results = await Future.wait([
        groupsFuture,
        peopleFuture,
        eventsFuture,
        fanWorksFuture,
      ]);
      final groups = results[0];
      final people = results[1];
      final events = results[2];
      final fanWorks = results[3];
      return Success(
        DiscoverySearchResults(
          groups: _uniqueBy(
            groups.docs.map((doc) => Group.fromMap(doc.data(), id: doc.id)),
            (group) => group.id,
          ),
          people: _uniqueBy(
            people.docs.map(
              (doc) => PublicProfile.fromMap(doc.data(), uid: doc.id),
            ),
            (person) => person.uid,
          ),
          events: _uniqueBy(
            events.docs.map(
              (doc) => PubgetEvent.fromMap(doc.data(), id: doc.id),
            ),
            (event) => event.id,
          ),
          fanWorks: _uniqueBy(
            fanWorks.docs.map(
              (doc) => FanWorkPreview.fromMap(doc.data(), id: doc.id),
            ),
            (work) => work.id,
          ),
        ),
      );
    } on Object catch (error) {
      return FailureResult(discoveryFailureFrom(error));
    }
  }
}

Group? _groupFromItem(DiscoveryItem item) {
  final data = Map<String, dynamic>.from(item.metadata);
  if (item.targetId.isEmpty) return null;
  return Group.fromMap(data, id: item.targetId);
}

PublicProfile _personFromItem(DiscoveryItem item) {
  return PublicProfile.fromMap(item.metadata, uid: item.targetId);
}

List<T> _uniqueBy<T>(Iterable<T> items, String Function(T value) idOf) {
  final seen = <String>{};
  final unique = <T>[];
  for (final item in items) {
    final id = idOf(item);
    if (id.isEmpty || !seen.add(id)) continue;
    unique.add(item);
  }
  return List<T>.unmodifiable(unique);
}
