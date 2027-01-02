import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/features/anime/data/anilist_mapper.dart';
import 'package:pubget/features/anime/data/anime_cache_codec.dart';
import 'package:pubget/features/anime/data/jikan_mapper.dart';
import 'package:pubget/features/anime/models/anime_models.dart';

import 'anime_test_support.dart';

void main() {
  test('maps a Jikan anime payload into the domain model', () {
    final anime = mapJikanAnime(jsonDecode(sampleAnimeJson) as Map<String, dynamic>);
    expect(anime, isNotNull);
    expect(anime!.id, '52991');
    expect(anime.title, 'Frieren');
    expect(anime.alternativeTitles, contains("Frieren: Beyond Journey's End"));
    expect(anime.score, 9.3);
    expect(anime.rank, 1);
    expect(anime.season, AnimeSeason.fall);
    expect(anime.year, 2023);
    expect(anime.studios, <String>['Madhouse']);
    expect(anime.images.thumbnailUrl, 'https://example.test/thumb.jpg');
    expect(anime.trailerUrl, 'https://youtube.test/watch?v=abc');
    expect(anime.genres.map((g) => g.kind), containsAll(<AnimeTagKind>[AnimeTagKind.genre, AnimeTagKind.theme]));
  });

  test('deduplicates Jikan alternate titles, studios and related entries', () {
    final anime = mapJikanAnime(<String, Object?>{
      'mal_id': 900,
      'title': 'Example',
      'title_english': 'Example English',
      'title_synonyms': <String>[
        'Example English',
        'Example Alt',
        'Example Alt',
      ],
      'studios': <Object?>[
        <String, Object?>{'name': 'Studio A'},
        <String, Object?>{'name': 'Studio A'},
      ],
      'relations': <Object?>[
        <String, Object?>{
          'relation': 'Sequel',
          'entry': <Object?>[
            <String, Object?>{'mal_id': 901, 'name': 'Next', 'type': 'anime'},
            <String, Object?>{'mal_id': 901, 'name': 'Next', 'type': 'anime'},
          ],
        },
      ],
    });

    expect(anime?.alternativeTitles, <String>['Example English', 'Example Alt']);
    expect(anime?.studios, <String>['Studio A']);
    expect(anime?.relations, hasLength(1));
  });

  test('maps AniList titles, season, sequel relation and canonical IDs', () {
    final anime = mapAniListAnime(<String, Object?>{
      'id': 100,
      'idMal': 52991,
      'title': <String, Object?>{
        'userPreferred': 'Frieren',
        'romaji': 'Sousou no Frieren',
        'english': "Frieren: Beyond Journey's End",
        'native': '葬送のフリーレン',
      },
      'status': 'FINISHED',
      'season': 'FALL',
      'startDate': <String, Object?>{'year': 2023, 'month': 9, 'day': 29},
      'relations': <String, Object?>{
        'edges': <Object?>[
          <String, Object?>{
            'relationType': 'SEQUEL',
            'node': <String, Object?>{
              'id': 101,
              'title': <String, Object?>{'romaji': 'Next Season'},
              'type': 'ANIME',
              'format': 'TV',
            },
          },
          <String, Object?>{
            'relationType': 'PREQUEL',
            'node': <String, Object?>{
              'id': 102,
              'idMal': 700,
              'title': <String, Object?>{'romaji': 'Previous Season'},
              'type': 'ANIME',
              'format': 'TV',
            },
          },
        ],
      },
    });

    expect(anime, isNotNull);
    expect(anime!.id, '52991');
    expect(anime.title, 'Frieren');
    expect(anime.titleJapanese, '葬送のフリーレン');
    expect(anime.alternativeTitles, contains('Sousou no Frieren'));
    expect(anime.alternativeTitles, contains("Frieren: Beyond Journey's End"));
    expect(anime.season, AnimeSeason.fall);
    expect(anime.year, 2023);
    expect(anime.relations, hasLength(2));
    expect(anime.relations.first.id, 'anilist:101');
    expect(anime.relations.first.relation, 'sequel');
    expect(anime.relations.last.id, '700');
  });

  test('durable anime cache retains provider IDs for cross-system lookup', () {
    final anime = mapAniListAnime(<String, Object?>{
      'id': 987,
      'idMal': 52991,
      'title': <String, Object?>{'romaji': 'Frieren'},
    })!;
    final restored = AnimeCacheCodec.animeFromMap(
      AnimeCacheCodec.animeToMap(anime),
    );
    expect(restored.id, '52991');
    expect(restored.providerIds, <String>['anilist:987', 'jikan:52991']);
  });

  test('anime models retain provider IDs for cross-system entity lookup', () {
    final jikan = mapJikanAnime(<String, Object?>{
      'mal_id': 52991,
      'title': 'Frieren',
    });
    expect(jikan?.id, '52991');
    expect(jikan?.providerIds, <String>['jikan:52991']);

    final anilist = mapAniListAnime(<String, Object?>{
      'id': 987,
      'idMal': 52991,
      'title': <String, Object?>{'romaji': 'Frieren'},
    });
    expect(anilist?.id, '52991');
    expect(
      anilist?.providerIds,
      <String>['anilist:987', 'jikan:52991'],
    );
  });

  test('AniList anime relations remain navigable while manga relations do not', () {
    final relations = mapAniListRelations(<String, Object?>{
      'edges': <Object?>[
        <String, Object?>{
          'relationType': 'SEQUEL',
          'node': <String, Object?>{
            'id': 100,
            'type': 'ANIME',
            'format': 'TV',
            'title': <String, Object?>{'romaji': 'Next Season'},
          },
        },
        <String, Object?>{
          'relationType': 'PREQUEL',
          'node': <String, Object?>{
            'id': 101,
            'type': 'ANIME',
            'format': 'MOVIE',
            'title': <String, Object?>{'romaji': 'Previous Film'},
          },
        },
        <String, Object?>{
          'relationType': 'ADAPTATION',
          'node': <String, Object?>{
            'id': 102,
            'type': 'MANGA',
            'title': <String, Object?>{'romaji': 'Original Manga'},
          },
        },
      ],
    });

    expect(relations, hasLength(3));
    expect(relations[0].isAnime, isTrue);
    expect(relations[1].isAnime, isTrue);
    expect(relations[2].isAnime, isFalse);
  });

  test('maps AniList native-only IDs into a separate namespace', () {
    final anime = mapAniListAnime(<String, Object?>{
      'id': 987,
      'title': <String, Object?>{'romaji': 'Native only'},
    });

    expect(anime?.id, 'anilist:987');
  });

  test('maps characters including voice actors', () {
    final payload = jsonDecode(sampleCharactersJson) as Map<String, dynamic>;
    final characters = mapJikanCharacters(payload['data']);
    expect(characters, hasLength(1));
    expect(characters.first.name, 'Frieren');
    expect(characters.first.role, 'Main');
    expect(characters.first.voiceActors.first.name, 'Ueda, Reina');
  });

  test('retains biography on character catalog entries when supplied', () {
    final characters = mapJikanCharacters(<Object?>[
      <String, Object?>{
        'character': <String, Object?>{
          'mal_id': 10,
          'name': 'Frieren',
          'about': 'An elf mage.',
        },
        'role': 'Main',
      },
    ]);
    expect(characters.single.about, 'An elf mage.');
  });

  test('maps a full character profile', () {
    final character = mapJikanCharacterFull(<String, Object?>{
      'mal_id': 10,
      'url': 'https://myanimelist.net/character/10',
      'name': 'Frieren',
      'name_kanji': 'フリーレン',
      'about': 'An elf mage.',
      'nicknames': <String>['Frieren'],
      'favorites': 9,
      'images': <String, Object?>{
        'jpg': <String, Object?>{'image_url': 'https://example.test/char.jpg'},
      },
      'anime': <Object?>[
        <String, Object?>{
          'role': 'Main',
          'anime': <String, Object?>{
            'mal_id': 52991,
            'title': 'Frieren',
            'url': 'https://myanimelist.net/anime/52991',
          },
        },
      ],
      'manga': <Object?>[
        <String, Object?>{
          'role': 'Main',
          'manga': <String, Object?>{
            'mal_id': 126996,
            'title': 'Sousou no Frieren',
          },
        },
      ],
      'voices': <Object?>[
        <String, Object?>{
          'language': 'Japanese',
          'person': <String, Object?>{
            'mal_id': 44,
            'name': 'Ueda, Reina',
          },
        },
      ],
    });
    expect(character, isNotNull);
    expect(character!.about, 'An elf mage.');
    expect(character.nameKanji, 'フリーレン');
    expect(character.nicknames, <String>['Frieren']);
    expect(character.favorites, 9);
    expect(character.animeography, hasLength(1));
    expect(character.animeography.single.title, 'Frieren');
    expect(character.mangaography, hasLength(1));
    expect(character.voiceActors.single.name, 'Ueda, Reina');
    expect(character.voiceActors.single.language, 'Japanese');
    expect(character.url, 'https://myanimelist.net/character/10');
  });

  test('deduplicates repeated Jikan characters by provider identity', () {
    final characters = mapJikanCharacters(<Object?>[
      <String, Object?>{
        'character': <String, Object?>{'mal_id': 10, 'name': 'Frieren'},
        'role': 'Main',
      },
      <String, Object?>{
        'character': <String, Object?>{'mal_id': 10, 'name': 'Frieren'},
        'role': 'Supporting',
      },
      <String, Object?>{
        'character': <String, Object?>{'mal_id': 11, 'name': 'Fern'},
        'role': 'Main',
      },
    ]);
    expect(characters.map((item) => item.id), <String>['10', '11']);
  });

  test('deduplicates Jikan staff and preserves all distinct credits', () {
    final staff = mapJikanStaff(<Object?>[
      <String, Object?>{
        'person': <String, Object?>{'mal_id': 44, 'name': 'Staff A'},
        'positions': <String>['Director'],
      },
      <String, Object?>{
        'person': <String, Object?>{'mal_id': 44, 'name': 'Staff A'},
        'positions': <String>['Episode Director', 'Director'],
      },
    ]);
    expect(staff, hasLength(1));
    expect(staff.single.roles, <String>['Director', 'Episode Director']);
  });

  test('AniList character profiles deduplicate voice actors and reject invalid IDs', () {
    final character = mapAniListCharacter(<String, Object?>{
      'id': 10,
      'name': <String, Object?>{'full': 'Frieren'},
      'voiceActors': <String, Object?>{
        'nodes': <Object?>[
          <String, Object?>{
            'id': 44,
            'name': <String, Object?>{'full': 'Atsumi Tanezaki'},
            'language': 'Japanese',
          },
          <String, Object?>{
            'id': 44,
            'name': <String, Object?>{'full': 'Atsumi Tanezaki'},
            'language': 'Japanese',
          },
        ],
      },
    });
    expect(character?.id, 'anilist:10');
    expect(character?.voiceActors, hasLength(1));
    expect(
      mapAniListCharacter(<String, Object?>{
        'id': 0,
        'name': <String, Object?>{'full': 'Invalid'},
      }),
      isNull,
    );
  });

  test('deduplicates AniList character identities and namespaces provider IDs', () {
    final characters = mapAniListCharacters(<Object?>[
      <String, Object?>{
        'id': 10,
        'name': <String, Object?>{'full': 'Frieren'},
      },
      <String, Object?>{
        'id': 10,
        'name': <String, Object?>{'full': 'Frieren duplicate'},
      },
      <String, Object?>{
        'id': 11,
        'name': <String, Object?>{'full': 'Fern'},
      },
    ]);
    expect(characters.map((item) => item.id), <String>['anilist:10', 'anilist:11']);
    expect(characters.first.name, 'Frieren');
  });

  test('deduplicates AniList staff while merging distinct roles', () {
    final staff = mapAniListStaff(<Object?>[
      <String, Object?>{
        'node': <String, Object?>{
          'id': 44,
          'name': <String, Object?>{'full': 'Staff A'},
        },
        'role': 'Director',
      },
      <String, Object?>{
        'node': <String, Object?>{
          'id': 44,
          'name': <String, Object?>{'full': 'Staff A'},
        },
        'role': 'Episode Director',
      },
    ]);
    expect(staff, hasLength(1));
    expect(staff.single.roles, <String>['Director', 'Episode Director']);
  });

  test('splits Jikan about text into facts and narrative', () {
    final sections = CharacterAboutSections.parse(
      'Birthday: Unknown\nHeight: 150 cm\n\nAn elf mage who has lived for centuries.',
    );
    expect(sections.facts, hasLength(2));
    expect(sections.facts.first.label, 'Birthday');
    expect(sections.facts.first.value, 'Unknown');
    expect(sections.narrative, contains('An elf mage'));
  });

  test('reads structured age birthday height weight and arabic name', () {
    final sections = CharacterAboutSections.parse(
      'Arabic name: ميكاسا أكرمان\nAge: 19\nBirthday: Feb 10\nHeight: 176 cm\nWeight: 70 kg\n\nA soldier from the Survey Corps.',
    );
    expect(sections.arabicName, 'ميكاسا أكرمان');
    expect(sections.age, '19');
    expect(sections.birthday, 'Feb 10');
    expect(sections.height, '176 cm');
    expect(sections.weight, '70 kg');
    expect(sections.narrative, contains('Survey Corps'));
  });

  test('parses unlabeled height and age lines from Jikan about', () {
    final sections = CharacterAboutSections.parse(
      'Height 158 cm\nAge 1000+\n\nAn ancient elf.',
    );
    expect(sections.facts.map((item) => item.label), containsAll(<String>['Height', 'Age']));
    expect(sections.narrative, contains('An ancient elf'));
  });

  test('skips malformed anime entries instead of throwing', () {
    final items = mapJikanAnimeList(<Object?>[
      <String, Object?>{'mal_id': 1},
      jsonDecode(sampleAnimeJson),
    ]);
    expect(items, hasLength(1));
    expect(items.single.id, '52991');
  });

  test('maps season years newest first', () {
    final years = mapJikanSeasons(<Object?>[
      <String, Object?>{
        'year': 2024,
        'seasons': <String>['winter', 'spring'],
      },
      <String, Object?>{
        'year': 2026,
        'seasons': <String>['fall'],
      },
    ]);
    expect(years.first.year, 2026);
    expect(years.first.seasons, <AnimeSeason>[AnimeSeason.fall]);
  });
}
