import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/features/groups/data/sticker_catalog.dart';
import 'package:pubget/features/kirari/data/kirari_repository.dart';
import 'package:pubget/features/kirari/screens/kirari_feed_page.dart';

class _FakeCommentsRepository extends Fake implements KirariRepository {
  _FakeCommentsRepository(this.firstPage, {this.nextPage = const []});

  final List<Map<String, dynamic>> firstPage;
  final List<Map<String, dynamic>> nextPage;
  final List<String> actions = <String>[];
  int calls = 0;

  @override
  Future<KirariCommentPage> getCommentsPage(
    String reelId, {
    String? before,
    int limit = 30,
  }) async {
    calls++;
    return before == null
        ? KirariCommentPage(
            items: firstPage,
            hasMore: nextPage.isNotEmpty,
            nextCursor: nextPage.isEmpty ? null : 'c29',
          )
        : KirariCommentPage(
            items: nextPage,
            hasMore: false,
            nextCursor: null,
          );
  }

  @override
  Future<void> commentAction(
    String reelId,
    String commentId,
    String kind,
  ) async {
    actions.add('$kind:$commentId');
  }
}

KirariReel _reel() => const KirariReel(
  id: 'reel-1',
  creatorId: 'creator',
  caption: 'caption',
  videoUrl: '',
  coverUrl: '',
  durationSeconds: 10,
  likesCount: 0,
  commentsCount: 2,
);

Map<String, dynamic> _comment(String id, {bool pinned = false}) =>
    <String, dynamic>{
      'id': id,
      'text': 'text-$id',
      'authorId': 'viewer',
      'status': 'published',
      'pinned': pinned,
      'likesCount': 0,
    };

Future<void> _pump(
  WidgetTester tester,
  _FakeCommentsRepository repository, {
  String currentUserId = 'viewer',
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: KirariCommentsSheet(
          reel: _reel(),
          repository: repository,
          currentUserId: currentUserId,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('creator sees the pinned badge and can unpin', (tester) async {
    final repository = _FakeCommentsRepository([
      _comment('c1', pinned: true),
      _comment('c2'),
    ]);

    await _pump(tester, repository, currentUserId: 'creator');

    expect(find.text('Pinned'), findsOneWidget);
    await tester.tap(find.byType(PopupMenuButton<String>).first);
    await tester.pumpAndSettle();
    expect(find.text('Unpin comment'), findsOneWidget);
    expect(find.text('Pin comment'), findsNothing);

    await tester.tap(find.text('Unpin comment'));
    await tester.pumpAndSettle();
    expect(repository.actions, contains('unpin:c1'));
  });

  testWidgets('a viewer cannot pin or unpin someone else\'s comment', (
    tester,
  ) async {
    final repository = _FakeCommentsRepository([_comment('c1', pinned: true)]);

    await _pump(tester, repository);

    expect(find.text('Pinned'), findsOneWidget);
    await tester.tap(find.byType(PopupMenuButton<String>).first);
    await tester.pumpAndSettle();
    expect(find.text('Pin comment'), findsNothing);
    expect(find.text('Unpin comment'), findsNothing);
    expect(find.text('Report comment'), findsOneWidget);
  });

  testWidgets('a sticker comment renders the catalog sticker instead of empty text', (
    tester,
  ) async {
    final repository = _FakeCommentsRepository([
      <String, dynamic>{
        'id': 'sticker-1',
        'text': '',
        'stickerKey': 'reactions/heart',
        'authorId': 'viewer',
        'status': 'published',
        'likesCount': 0,
      },
    ]);

    await _pump(tester, repository);

    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is StickerMark && widget.stickerKey == 'reactions/heart',
      ),
      findsOneWidget,
    );
    expect(find.byWidgetPredicate((widget) =>
        widget is Text && widget.data == 'text-sticker-1'), findsNothing);
  });

  testWidgets('loading another page does not duplicate a comment', (
    tester,
  ) async {
    final firstPage = List<Map<String, dynamic>>.generate(
      30,
      (index) => _comment('c$index'),
    );
    final repository = _FakeCommentsRepository(
      firstPage,
      nextPage: [_comment('c29')],
    );

    await _pump(tester, repository);
    await tester.scrollUntilVisible(
      find.text('Load more comments'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('Load more comments'), findsOneWidget);

    await tester.tap(find.text('Load more comments'));
    await tester.pumpAndSettle();

    expect(repository.calls, 2);
    expect(find.text('text-c29'), findsOneWidget);
  });
}
