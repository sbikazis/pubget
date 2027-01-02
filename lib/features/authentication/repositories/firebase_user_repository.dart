import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart' hide Result;

import '../../../core/errors/failure.dart';
import '../../../core/identity/identity_worker_client.dart';
import '../../../core/errors/firebase_failure_mapper.dart';
import '../../../core/errors/result.dart';
import '../../../core/media/media_url_uploader.dart';
import '../../../core/media/media_repository_factory.dart';
import '../../../core/media/media_validation.dart';
import '../models/pubget_user.dart';
import '../models/username_status.dart';
import 'user_repository.dart';

final class FirebaseUserRepository implements UserRepository {
  FirebaseUserRepository({
    FirebaseFirestore? firestore,
    FirebaseFunctions? functions,
    MediaUrlUploader? mediaUploader,
    IdentityWorkerClient? identityClient,
  }) : _firestore = firestore ?? FirebaseFirestore.instance,
       _identityClient = identityClient ?? IdentityWorkerClient(),
       _mediaUploader = mediaUploader;

  final FirebaseFirestore _firestore;
  final IdentityWorkerClient _identityClient;

  /// Avatar bytes always use the shared Cloudflare media stack.
  MediaUrlUploader? _mediaUploader;

  MediaUrlUploader get _uploader => _mediaUploader ??= RepositoryMediaUrlUploader(
    repository: createMediaRepository(),
  );

  CollectionReference<Map<String, dynamic>> get _users =>
      _firestore.collection('users');

  @override
  Future<Result<PubgetUser>> createUserProfile(PubgetUser user) async {
    try {
      final data = user.toMap()
        ..remove('id')
        ..remove('favoriteAnimeIds');
      await _users.doc(user.id).set(data);
      return Success<PubgetUser>(user);
    } on Object catch (error) {
      return FailureResult<PubgetUser>(_mapIdentityOrFirebaseFailure(error));
    }
  }

  @override
  Future<Result<PubgetUser?>> getUserProfile(String userId) async {
    try {
      final snapshot = await _users.doc(userId).get();
      if (!snapshot.exists || snapshot.data() == null) {
        return const Success<PubgetUser?>(null);
      }
      final data = Map<String, dynamic>.from(snapshot.data()!);
      final createdAt = data['createdAt'];
      if (createdAt is Timestamp) data['createdAt'] = createdAt.toDate();
      return Success<PubgetUser?>(PubgetUser.fromMap(data, id: snapshot.id));
    } on Object catch (error) {
      return FailureResult<PubgetUser?>(_mapFailure(error));
    }
  }

  @override
  Future<Result<PubgetUser>> updateUserProfile(PubgetUser user) async {
    try {
      // Account/profile changes share the server-side validation path. This
      // keeps username reservations, privacy projection and completion state
      // atomic with the user document instead of mixing callable and client
      // writes.
      final data = user.toMap()
        ..remove('id')
        ..remove('email')
        ..remove('createdAt')
        ..remove('hasSkippedOnboarding')
        ..remove('favoriteAnimeIds');
      if (user.username == null || user.username!.trim().isEmpty) {
        data.remove('username');
      }
      if (user.language == null) {
        data.remove('language');
      }
      await _identityClient.post('/identity/profile/update', data);
      return Success<PubgetUser>(user);
    } on Object catch (error) {
      return FailureResult<PubgetUser>(_mapIdentityOrFirebaseFailure(error));
    }
  }

  @override
  Future<Result<String>> uploadAvatar({
    required String userId,
    required Uint8List bytes,
    String contentType = 'image/jpeg',
  }) async {
    return _uploader.uploadImage(
      ownerUid: userId,
      bytes: bytes,
      claimedContentType: contentType,
      fileName: imageFileNameForUpload(
        bytes: bytes,
        contentType: contentType,
        prefix: 'avatar',
      ),
    );
  }

  @override
  Future<Result<UsernameStatus>> checkUsernameAvailable(String username) async {
    try {
      final data = await _identityClient.post(
        '/identity/username/check', {'username': username},
      );
      final available = data['available'] as bool? ?? false;
      final normalized = data['normalized'] as String? ?? '';
      final reason = data['reason'] as String?;
      if (available) return Success<UsernameStatus>(UsernameStatus.available(normalized));
      final cause = switch (reason) {
        'empty' => UsernameStatusCause.empty,
        'invalid' || 'too-short' || 'too-long' ||
        'invalid-characters' || 'invalid-start' => UsernameStatusCause.invalid,
        'taken' => UsernameStatusCause.taken,
        _ => UsernameStatusCause.serverError,
      };
      return Success<UsernameStatus>(UsernameStatus.unavailable(cause));
    } on Object catch (error) {
      return FailureResult<UsernameStatus>(_mapIdentityOrFirebaseFailure(error));
    }
  }

  @override
  Future<Result<String>> reserveUsername(String username) async {
    try {
      final data = await _identityClient.post(
        '/identity/username/reserve', {'username': username},
      );
      final normalized = data['normalized'] as String? ?? '';
      if (normalized.isEmpty) {
        return const FailureResult<String>(
          UnknownError('The username could not be reserved.'),
        );
      }
      return Success<String>(normalized);
    } on Object catch (error) {
      return FailureResult<String>(_mapIdentityOrFirebaseFailure(error));
    }
  }

  @override
  Future<Result<void>> updateLanguage(String language) async {
    try {
      await _identityClient.post(
        '/identity/profile/update', {'language': language},
      );
      return const Success<void>(null);
    } on Object catch (error) {
      return FailureResult<void>(_mapIdentityOrFirebaseFailure(error));
    }
  }

  static Failure _mapIdentityOrFirebaseFailure(Object error) {
    if (error is IdentityWorkerException) {
      return switch (error.statusCode) {
        400 || 412 || 409 => ValidationError(
          error.statusCode == 409 ? 'This username is already taken.' : error.message,
        ),
        401 || 403 => const PermissionError(
          'You do not have permission to update this profile.',
        ),
        404 => const NotFoundError('Profile not found.'),
        408 => const TimeoutError('The profile request timed out.'),
        429 => const RateLimitedError('Too many profile requests. Please wait.'),
        _ => const UnavailableError('The profile service is temporarily unavailable.'),
      };
    }
    return _mapFailure(error);
  }

  static Failure _mapFailure(Object error) {
    if (error is FirebaseFunctionsException) {
      return switch (error.code) {
        'permission-denied' || 'unauthorized' => const PermissionError(
          'You do not have permission to update this profile.',
        ),
        'not-found' => const NotFoundError('Profile not found.'),
        'already-exists' => const ValidationError(
          'This username is already taken.',
        ),
        'unavailable' => const UnavailableError('The profile service is temporarily unavailable.'),
        'deadline-exceeded' => const TimeoutError('The profile request timed out.'),
        'resource-exhausted' => const RateLimitedError('Too many profile requests. Please wait.'),
        _ => mapFirebaseFailure(error, message: 'Profile update failed.'),
      };
    }
    if (error is FirebaseException) {
      return switch (error.code) {
        'permission-denied' || 'unauthorized' => const PermissionError(
          'You do not have permission to update this profile.',
        ),
        'not-found' => const NotFoundError('Profile not found.'),
        'already-exists' => const ValidationError(
          'This username is already taken.',
        ),
        'unavailable' => const UnavailableError('The profile service is temporarily unavailable.'),
        'deadline-exceeded' => const TimeoutError('The profile request timed out.'),
        _ => mapFirebaseFailure(error, message: 'Profile update failed.'),
      };
    }
    return mapFirebaseFailure(error, message: 'We could not save this profile.');
  }
}
