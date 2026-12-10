import '../../../core/errors/result.dart';
import '../../groups/models/group_models.dart';
import '../../social/models/public_profile.dart';
import '../models/home_models.dart';

abstract interface class HomeRepository {
  Future<Result<List<Group>>> getPromotedGroups({int limit = 10, Group? after});
  Future<Result<List<Group>>> getRisingGroups({int limit = 10, Group? after});
  Future<Result<List<Group>>> getRecommendedGroups({
    int limit = 10,
    Group? after,
  });
  Future<Result<List<Group>>> getCommunityActivity({
    int limit = 10,
    Group? after,
  });
  Future<Result<List<PublicProfile>>> getRecommendedPeople({
    required String userId,
    int limit = 10,
    PublicProfile? after,
  });
  Future<Result<DiscoveryFeed>> getDiscoveryFeed({
    String? section,
    String? cursor,
    int limit = 8,
  });

  /// Master Spec §5.3 sections that need a real signal (anime of the week,
  /// popular characters, rising creators, friends' activity, freshest
  /// content). Default keeps existing test doubles honest: no fabricated rows.
  Future<Result<DiscoveryFeed>> getHomeSections({
    String? section,
    int limit = 8,
  });

  Future<Result<DiscoverySearchResults>> search(String query);
}
