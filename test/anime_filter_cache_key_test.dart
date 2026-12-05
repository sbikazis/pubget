import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/features/anime/models/anime_models.dart';

void main() {
  test('cache key includes every filter constraint', () {
    const base = AnimeSearchFilter();
    final variants = <AnimeSearchFilter>[
      base.copyWith(text: 'naruto'),
      base.copyWith(genreId: 'action'),
      base.copyWith(studioId: 'studio-1'),
      base.copyWith(type: AnimeTypeFilter.movie),
      base.copyWith(season: AnimeSeason.spring),
      base.copyWith(year: 2026),
      base.copyWith(airing: AnimeAiringFilter.airing),
      base.copyWith(ageRating: AnimeAgeFilter.adult),
      base.copyWith(minScore: 7),
      base.copyWith(maxScore: 9),
      base.copyWith(sort: AnimeSearchSort.title),
    ];

    final keys = <String>{base.cacheKey, ...variants.map((v) => v.cacheKey)};

    expect(keys.length, variants.length + 1);
  });

  test('clearing a constraint restores the original cache key', () {
    const base = AnimeSearchFilter();
    final filtered = base.copyWith(
      airing: AnimeAiringFilter.finished,
      ageRating: AnimeAgeFilter.teens,
    );
    final cleared = filtered.copyWith(clearAiring: true, clearAgeRating: true);

    expect(cleared.cacheKey, base.cacheKey);
  });
}
