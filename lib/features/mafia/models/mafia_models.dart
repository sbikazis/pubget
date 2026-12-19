import 'package:cloud_firestore/cloud_firestore.dart';

/// Server-enforced Mafia lobby bounds (Master Spec 13.2).
abstract final class MafiaLimits {
  static const int minPlayers = 7;
  static const int maxPlayers = 15;
}

enum MafiaPhase {
  waiting,
  starting,
  night,
  day,
  discussion,
  voting,
  revote,
  voteResult,
  resolution,
  roleReveal,
  gameOver,
  finished,
  cancelled,
}

final class MafiaGame {
  MafiaGame({
    required this.id,
    required this.groupId,
    required this.createdBy,
    required String status,
    required String currentPhase,
    required this.playersCount,
    required this.minPlayers,
    required this.maxPlayers,
    this.currentDay = 0,
    this.currentNight = 0,
    this.winner,
    this.countdownEndsAt,
    this.phaseEndsAt,
    this.startedAt,
    this.endedAt,
    this.currentSpeakerId,
    this.revoteCandidates = const <String>[],
    int? voteRound,
  })  : status = normalizeMafiaPhase(status),
        currentPhase = normalizeMafiaPhase(currentPhase),
        voteRound = voteRound ?? 1;

  final String id;
  final String groupId;
  final String createdBy;
  final String status;
  final String currentPhase;
  final int playersCount;
  final int minPlayers;
  final int maxPlayers;
  final int currentDay;
  final int currentNight;
  final String? winner;
  final DateTime? countdownEndsAt;
  final DateTime? phaseEndsAt;
  final DateTime? startedAt;
  final DateTime? endedAt;
  final String? currentSpeakerId;
  final List<String> revoteCandidates;

  /// Server rounds are 1-based; a second round inside `VOTING` is a re-vote.
  final int voteRound;

  bool get isLobby => status == 'waiting' || status == 'starting';
  bool get isFinished =>
      status == 'finished' || status == 'game_over' || status == 'cancelled';
  bool get canLeaveViaServer =>
      status == 'starting' ||
      status == 'role_reveal' ||
      status == 'night' ||
      status == 'day' ||
      status == 'discussion' ||
      status == 'voting' ||
      status == 'revote' ||
      status == 'vote_result' ||
      status == 'resolution';

  bool get isNight => currentPhase == 'night';
  bool get isDay => currentPhase == 'day';
  bool get isDiscussion => currentPhase == 'discussion';
  bool get isVoting => currentPhase == 'voting';
  bool get isRevote => isVoting && voteRound > 1;

  factory MafiaGame.fromMap(Map<String, dynamic> map, {required String id}) {
    return MafiaGame(
      id: id,
      groupId: map['groupId'] as String? ?? '',
      createdBy: map['createdBy'] as String? ?? '',
      status: map['status'] as String? ?? 'waiting',
      currentPhase: map['currentPhase'] as String? ?? map['status'] as String? ??
          'waiting',
      playersCount: (map['playersCount'] as num?)?.toInt() ?? 0,
      minPlayers: (map['minPlayers'] as num?)?.toInt() ?? MafiaLimits.minPlayers,
      maxPlayers: (map['maxPlayers'] as num?)?.toInt() ?? MafiaLimits.maxPlayers,
      currentDay: (map['currentDay'] as num?)?.toInt() ?? 0,
      currentNight: (map['currentNight'] as num?)?.toInt() ?? 0,
      winner: map['winner'] as String?,
      countdownEndsAt: _date(map['countdownEndsAt']),
      phaseEndsAt: _date(map['phaseEndsAt']),
      startedAt: _date(map['startedAt']),
      endedAt: _date(map['endedAt']),
      currentSpeakerId: map['currentSpeakerId'] as String?,
      revoteCandidates: (map['revoteCandidates'] as List<dynamic>? ?? const [])
          .whereType<String>()
          .toList(growable: false),
      voteRound: (map['voteRound'] as num?)?.toInt(),
    );
  }
}

/// The server persists phases as uppercase strings (`NIGHT`, `VOTING`, ...).
/// The client works in one canonical lowercase vocabulary so a phase can be
/// compared once, whichever side produced it.
String normalizeMafiaPhase(String? value) =>
    (value ?? '').trim().toLowerCase();

final class MafiaPlayer {
  const MafiaPlayer({
    required this.userId,
    required this.username,
    this.avatar = '',
    this.isAlive = true,
    this.isDisconnected = false,
    this.hasLeft = false,
    this.canSpeak = true,
    this.canVote = true,
    this.canUseAbility = true,
    this.revealedRole = false,
    this.canSayLastWords = false,
    this.lastWords,
  });

  final String userId;
  final String username;
  final String avatar;
  final bool isAlive;
  final bool isDisconnected;
  final bool hasLeft;
  final bool canSpeak;
  final bool canVote;
  final bool canUseAbility;
  final bool revealedRole;
  final bool canSayLastWords;
  final String? lastWords;

  factory MafiaPlayer.fromMap(Map<String, dynamic> map, {required String id}) {
    return MafiaPlayer(
      userId: map['userId'] as String? ?? id,
      username: map['username'] as String? ?? id,
      avatar: map['avatar'] as String? ?? '',
      isAlive: map['isAlive'] != false,
      isDisconnected: map['isDisconnected'] == true,
      hasLeft: map['hasLeft'] == true,
      canSpeak: map['canSpeak'] != false,
      canVote: map['canVote'] != false,
      canUseAbility: map['canUseAbility'] != false,
      revealedRole: map['revealedRole'] == true,
      canSayLastWords: map['canSayLastWords'] == true,
      lastWords: map['lastWords'] as String?,
    );
  }
}

final class MafiaPrivateState {
  const MafiaPrivateState({
    this.role = '',
    this.team = '',
    this.assigned = false,
    this.mafiaTeammateIds = const <String>[],
    this.lastInvestigationResult,
    this.lastDonInvestigationResult,
  });

  final String role;
  final String team;
  final bool assigned;
  final List<String> mafiaTeammateIds;
  final Map<String, dynamic>? lastInvestigationResult;
  final Map<String, dynamic>? lastDonInvestigationResult;

  factory MafiaPrivateState.fromMap(Map<String, dynamic>? map) {
    if (map == null) return const MafiaPrivateState();
    final role = map['role'] as String? ?? '';
    return MafiaPrivateState(
      role: role,
      team: map['team'] as String? ?? '',
      assigned: role.isNotEmpty,
      mafiaTeammateIds: (map['mafiaTeammateIds'] as List<dynamic>? ?? const [])
          .whereType<String>()
          .toList(growable: false),
      lastInvestigationResult: (map['lastInvestigationResult'] as Map?)
          ?.cast<String, dynamic>(),
      lastDonInvestigationResult: (map['lastDonInvestigationResult'] as Map?)
          ?.cast<String, dynamic>(),
    );
  }
}

DateTime? _date(dynamic value) {
  if (value is DateTime) return value;
  if (value is Timestamp) return value.toDate();
  if (value is String) return DateTime.tryParse(value);
  try {
    return value?.toDate() as DateTime?;
  } catch (_) {
    return null;
  }
}
