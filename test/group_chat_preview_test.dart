import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:skytide/chat_room_components.dart';
import 'package:skytide/chat_room_wallpaper.dart';
import 'package:skytide/db.dart';
import 'package:skytide/group_chat.dart';
import 'package:skytide/group_chat_store.dart';
import 'package:skytide/group_mentions.dart';
import 'package:skytide/theme.dart';
import 'package:skytide/tide_button_feedback.dart';
import 'package:skytide/tide_glass_island.dart';
import 'package:skytide/ui_group_chat.dart';

import 'support/sqlite_bridge.dart';

void main() {
  testWidgets('renders a populated SkyTide group room', (tester) async {
    const previewPath = String.fromEnvironment('GROUP_CHAT_PREVIEW_PATH');
    SharedPreferences.setMockInitialValues({});
    final bridge = SqliteBridge();
    final store = GroupChatStore.instance;
    final group = (await tester.runAsync(() async {
      if (previewPath.isNotEmpty) {
        await (FontLoader('TideFont')..addFont(
              rootBundle.load('assets/fonts/LXGWMarkerGothic-Regular.ttf'),
            ))
            .load();
        await (FontLoader(
          'MaterialIcons',
        )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
      }
      await bridge.open();
      final db = DBManager();
      await db.setKV('user_name', '预览用户');
      await db.setKV('show_chat_avatar', 'false');
      const members = [
        GroupMember('sky', '小天', ''),
        GroupMember('sea', '阿海', ''),
      ];
      for (final member in members) {
        await db.insertBot({'id': member.id, 'name': member.name});
      }
      final group = await store.create(members);
      await store.updateProfile(group.id, name: '周末小队', handoff: true);
      if (previewPath.isEmpty) {
        await store.setBackground(
          group.id,
          File('assets/emojitwo/1f600.png').absolute.path,
        );
      }
      final today = DateTime.now();
      final start = DateTime(today.year, today.month, today.day, 18, 42);
      int time(int minutes) =>
          start.add(Duration(minutes: minutes)).millisecondsSinceEpoch;
      for (final message in [
        GroupMessage(null, '预览用户', '明天去海边吗？天气预报说会放晴。', time(0)),
        GroupMessage('sea', '阿海', '那就九点在地铁站碰头？我带相机。', time(1)),
        GroupMessage(
          null,
          '预览用户',
          '@小天 你能发一下出门清单吗？',
          time(2),
          mentions: const [GroupMention(0, 3, 'sky')],
        ),
        GroupMessage('sky', '小天', '整理好啦。防晒记得带，海边风也大。', time(3)),
        GroupMessage(
          'sky',
          '小天',
          '',
          time(3),
          attachment: GroupAttachment(
            'file',
            File('README.md').absolute.path,
            '海边出行清单.md',
          ),
        ),
        GroupMessage('sea', '阿海', '收到，那就明早见！', time(4)),
      ]) {
        await store.append(group.id, message);
      }
      return (await store.get(group.id))!;
    }))!;
    addTearDown(bridge.close);
    await tester.binding.setSurfaceSize(const Size(392, 850));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final palette = TideTheme();
    final boundary = GlobalKey();
    final originalShadows = debugDisableShadows;
    if (previewPath.isNotEmpty) debugDisableShadows = false;
    try {
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: SkyTideThemeProvider(
            theme: palette,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: ThemeData(
                fontFamily: 'TideFont',
                colorScheme: ColorScheme.light(
                  primary: palette.primary,
                  secondary: palette.primaryLight,
                  surface: palette.surface,
                  onSurface: palette.textStrong,
                  surfaceContainerHighest: palette.surfaceVariant,
                  onSurfaceVariant: palette.textWeak,
                ),
                scaffoldBackgroundColor: Colors.transparent,
              ).withTideButtons(),
              home: GroupChatPage(group: group),
            ),
          ),
        ),
      );
      final last = find.text('收到，那就明早见！', findRichText: true);
      for (var i = 0; i < 120 && last.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 40));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      await tester.pumpAndSettle();
      expect(last.hitTestable(), findsOneWidget);
      expect(find.text('周末小队'), findsOneWidget);
      expect(find.text('阿海'), findsWidgets);
      expect(find.text('小天'), findsWidgets);
      expect(find.text('预览用户'), findsNothing);
      final composer = find.byType(SkyTideComposerIsland);
      final mention = find.descendant(
        of: find.byTooltip('提及机器人'),
        matching: find.byType(TideGlassIsland),
      );
      expect(mention, findsOneWidget);
      expect(
        tester.getRect(mention).bottom,
        lessThan(tester.getRect(composer).top),
      );
      expect(find.byTooltip('停止回复'), findsNothing);
      expect(find.byType(ChatFileBubble), findsOneWidget);
      expect(tester.takeException(), isNull);

      if (previewPath.isNotEmpty) {
        final render =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await render.toImage(pixelRatio: 2);
          try {
            final data = (await image.toByteData(
              format: ui.ImageByteFormat.png,
            ))!;
            await File(previewPath).writeAsBytes(data.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
      }
      if (previewPath.isEmpty) {
        final wallpaper = tester.widget<ChatRoomWallpaper>(
          find.byType(ChatRoomWallpaper),
        );
        expect(wallpaper.path, endsWith('1f600.png'));
        expect(wallpaper.inheritGlobal, isTrue);
      }
      await tester.enterText(find.byType(TextField), '你好');
      await tester.tap(find.byTooltip('表情'));
      await tester.pump();
      expect(find.text('Emoji'), findsOneWidget);
      expect(find.text('我的表情'), findsOneWidget);
      final emoji = find.descendant(
        of: find.byType(GridView),
        matching: find.byType(TideInkButton),
      );
      for (var i = 0; i < 100 && emoji.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      await tester.tap(emoji.first);
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        startsWith('你好'),
      );
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isNot('你好'),
      );
      expect(find.text('Emoji'), findsNothing);
      await tester.enterText(find.byType(TextField), '@小天 预览测试');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('发送'));
      await tester.pump();
      final stop = find.descendant(
        of: find.byTooltip('停止回复'),
        matching: find.byType(TideGlassIsland),
      );
      expect(stop.hitTestable(), findsOneWidget);
      expect(
        tester.getRect(stop).bottom,
        lessThan(tester.getRect(composer).top),
      );
      expect(
        tester.getRect(stop).left,
        greaterThan(tester.getRect(mention).right),
      );
      await tester.tap(stop);
      for (var i = 0; i < 120 && stop.evaluate().isNotEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 40));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      expect(stop, findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    } finally {
      debugDisableShadows = originalShadows;
    }
  });
}
