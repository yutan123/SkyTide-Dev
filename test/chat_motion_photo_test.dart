import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skytide/chat_media_groups.dart';
import 'package:skytide/chat_motion_photo.dart';
import 'package:skytide/chat_motion_photo_view.dart';
import 'package:skytide/chat_shared_media.dart';
import 'package:skytide/theme.dart';
import 'package:skytide/video_request.dart';

import 'support/motion_photo_fixture.dart';

void main() {
  late Directory root;
  setUp(
    () async => root = await Directory.systemTemp.createTemp('motion-test-'),
  );
  tearDown(() => root.delete(recursive: true));

  test('new, legacy and Samsung JPEGs preserve only the video range', () async {
    final clip = motionClip();
    final standard = motionJpeg(
      '<rdf:Description Camera:MotionPhoto="1">'
      '<Container:Item Item:Semantic="Primary" Item:Mime="image/jpeg"/>'
      '<Container:Item Item:Mime="video/mp4" Item:Length="${clip.length}" Item:Semantic="MotionPhoto"/>'
      '<Container:Item Item:Length="3" Item:Semantic="Depth"/>'
      '</rdf:Description>',
      [...clip, 5, 6, 7],
    );
    for (final bytes in [
      standard,
      legacyMotionJpeg(clip),
      samsungMotionJpeg(clip),
      samsungMotionJpeg(clip, pointer: true),
    ]) {
      final original = await File('${root.path}/image.jpg').writeAsBytes(bytes);
      final motion = (await ChatMotionPhoto.inspect(original.path))!;
      late String extracted;
      await motion.withVideo((path) async {
        extracted = path;
        expect(await File(path).readAsBytes(), clip);
        final request =
            jsonDecode(
                  await buildVideoRequestBody(
                    path: path,
                    mime: 'video/mp4',
                    model: 'video-test',
                    userText: '',
                  ),
                )
                as Map;
        final part = request['messages'][1]['content'][1];
        expect(part['type'], 'video_url');
        expect(
          part['video_url']['url'],
          'data:video/mp4;base64,${base64Encode(clip)}',
        );
      });
      expect(await File(extracted).exists(), isFalse);
      expect(await original.readAsBytes(), bytes);
    }
  });

  test(
    'HEIC and AVIF extract mpvd without marking ordinary images or MP4',
    () async {
      final clip = motionClip();
      for (final brand in ['heic', 'avif']) {
        final still = [
          ...box('ftyp', [...ascii.encode(brand), ...uint32(0)]),
          ...box('meta', List.filled(4, 0)),
        ];
        final file = await File(
          '${root.path}/cover.$brand',
        ).writeAsBytes(still);
        expect(await ChatMotionPhoto.inspect(file.path), isNull);
        await file.writeAsBytes([...still, ...box('mpvd', clip)]);
        final motion = (await ChatMotionPhoto.inspect(file.path))!;
        var extracted = '';
        await expectLater(
          motion.withVideo((path) async {
            extracted = path;
            expect(await File(path).readAsBytes(), clip);
            throw StateError('player closed');
          }),
          throwsStateError,
        );
        expect(await File(extracted).exists(), isFalse);
      }
      final standalone = await File(
        '${root.path}/normal.mp4',
      ).writeAsBytes(clip);
      expect(await ChatMotionPhoto.inspect(standalone.path), isNull);
    },
  );

  test(
    'invalid bounds, disabled motion, and audio-only MP4 stay still',
    () async {
      final clip = motionClip();
      for (final bytes in [
        motionJpeg('<rdf:Description/>', const []),
        motionJpeg('<rdf:Description/>', clip), // unmarked trailer
        legacyMotionJpeg(clip).sublist(0, legacyMotionJpeg(clip).length - 1),
        motionJpeg(
          '<rdf:Description Camera:MotionPhoto="0" Camera:MicroVideo="1" Camera:MicroVideoOffset="${clip.length}"/>',
          clip,
        ),
        legacyMotionJpeg(motionClip(handler: 'soun')),
      ]) {
        final file = await File('${root.path}/still.jpg').writeAsBytes(bytes);
        expect(await ChatMotionPhoto.inspect(file.path), isNull);
      }
    },
  );

  test(
    'live photos fold with stills and videos only inside their own send',
    () {
      final messages = [
        for (final (i, type) in [
          'image',
          'video',
          chatLivePhotoType,
          'document',
        ].indexed)
          {'id': 'm_12_$i', 'type': type, 'role': 'user'},
        {'id': 'm_13_0', 'type': chatLivePhotoType, 'role': 'user'},
      ];
      List<ChatMediaRow> rows([Set<String> expanded = const {}]) =>
          buildChatMediaRows(
            messages,
            isMedia: (m) =>
                const {'video', 'image', chatLivePhotoType}.contains(m['type']),
            expandedGroups: expanded,
          );
      expect(rows().map((r) => r.indexes), [
        [0, 1, 2],
        [3],
        [4],
      ]);
      expect(rows({rows().first.groupId!}).every((r) => !r.isGroup), isTrue);
    },
  );

  testWidgets('only a real live message shows the top-right playback badge', (
    tester,
  ) async {
    final path = '${root.path}/cover.png';
    await tester.runAsync(
      () => File(path).writeAsBytes(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aR2sAAAAASUVORK5CYII=',
        ),
      ),
    );
    await tester.pumpWidget(
      SkyTideThemeProvider(
        theme: TideTheme(),
        child: MaterialApp(
          home: Scaffold(
            body: Row(
              children: [
                ChatPhotoMessage(path: path),
                ChatPhotoMessage(
                  key: const Key('live'),
                  path: path,
                  livePhoto: true,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final badge = find.byType(ChatMotionPhotoBadge);
    expect(badge, findsOneWidget);
    final card = tester.getRect(find.byKey(const Key('live')));
    final icon = tester.getRect(badge);
    expect(icon.top - card.top, 7);
    expect(card.right - icon.right, 7);
  });
}
