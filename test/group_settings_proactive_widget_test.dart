import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:skytide/db.dart';
import 'package:skytide/group_chat.dart';
import 'package:skytide/group_chat_store.dart';
import 'package:skytide/theme.dart';
import 'package:skytide/tide_button_feedback.dart';
import 'package:skytide/tide_settings_group.dart';
import 'package:skytide/ui_group_chat.dart';

import 'support/sqlite_bridge.dart';

void main() {
  testWidgets(
    'group settings save on blur and exit, without storing invalid drafts',
    (tester) async {
      const previewPath = String.fromEnvironment('GROUP_SETTINGS_PREVIEW_PATH');
      final store = GroupChatStore.instance;
      SharedPreferences.setMockInitialValues({});
      final bridge = SqliteBridge();
      final group = (await tester.runAsync(() async {
        if (previewPath.isNotEmpty) {
          await (FontLoader('TideFont')..addFont(
                rootBundle.load('assets/fonts/LXGWMarkerGothic-Regular.ttf'),
              ))
              .load();
          await (FontLoader('MaterialIcons')
                ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
              .load();
        }
        await bridge.open();
        await DBManager().insertBot({'id': 'sky', 'name': '小天'});
        await DBManager().insertBot({'id': 'sea', 'name': '小海'});
        final group = await store.create([
          const GroupMember('sky', '小天', ''),
          const GroupMember('sea', '小海', ''),
        ]);
        await store.updateProfile(
          group.id,
          name: '周末小队',
          avatar: '',
          handoff: true,
        );
        return (await store.get(group.id))!;
      }))!;
      addTearDown(bridge.close);
      await tester.binding.setSurfaceSize(const Size(392, 850));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final palette = TideTheme();
      final boundary = GlobalKey();
      final originalShadows = debugDisableShadows;
      if (previewPath.isNotEmpty) debugDisableShadows = false;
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

      Future<void> waitFor(Finder finder) async {
        for (var i = 0; i < 120; i++) {
          await tester.pump(const Duration(milliseconds: 40));
          if (finder.evaluate().isNotEmpty) return;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
        expect(finder, findsWidgets);
      }

      await waitFor(find.text('发条消息，开始群聊。'));
      await tester.tap(find.byTooltip('群聊设置'));
      await tester.pumpAndSettle();
      expect(find.byType(TideSettingsGroup), findsNWidgets(3));
      expect(find.text('保存'), findsNothing);
      Future<GroupChat> savedGroup() async =>
          (await tester.runAsync(() => store.get(group.id)))!;
      Future<void> waitSaved(bool Function(GroupChat) matches) async {
        for (var i = 0; i < 100; i++) {
          await tester.pump(const Duration(milliseconds: 20));
          if (matches(await savedGroup())) return;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
        expect(matches(await savedGroup()), isTrue);
      }

      Finder field(String label) => find.byKey(ValueKey(label));
      String value(String label) =>
          tester.widget<TextField>(field(label)).controller!.text;
      expect(value('机器人互聊最大轮数'), '3');
      expect(field('最短'), findsNothing);
      await tester.tap(find.text('群聊主动消息'));
      await tester.pumpAndSettle();
      await waitSaved((saved) => saved.proactive.enabled);
      expect(value('最短'), '60');
      expect(value('最长'), '90');
      final interval = tester.widget<TextField>(field('最短')).decoration!;
      expect(interval.labelText, '最短（分钟）');
      expect(interval.fillColor, palette.surfaceVariant);
      expect(interval.border, isA<OutlineInputBorder>());
      expect(tester.takeException(), isNull);

      if (previewPath.isNotEmpty) {
        final render =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        try {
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
        } finally {
          debugDisableShadows = originalShadows;
        }
      }

      await tester.enterText(field('最短'), '100');
      expect((await savedGroup()).proactive.minMinutes, 60);
      await tester.tap(find.text('发言设置'));
      await waitFor(find.text('请输入 1–1440 分钟，且最短时间不能大于最长时间。'));
      expect((await savedGroup()).proactive.minMinutes, 60);
      await tester.tap(find.text('允许机器人接话'));
      await waitSaved((saved) => !saved.handoff);
      expect((await savedGroup()).proactive.minMinutes, 60);
      await tester.enterText(field('最长'), '120');
      await tester.enterText(field('机器人互聊最大轮数'), '4');
      await waitSaved(
        (saved) =>
            saved.proactive.minMinutes == 100 &&
            saved.proactive.maxMinutes == 120,
      );
      expect((await savedGroup()).maxHandoffRounds, 3);
      await tester.binding.handlePopRoute();
      await waitFor(find.text('发条消息，开始群聊。'));
      await tester.pumpAndSettle();
      expect(find.byType(TideSettingsGroup), findsNothing);
      await tester.runAsync(() async {
        final saved = (await store.get(group.id))!;
        expect(saved.proactive.enabled, isTrue);
        expect(saved.proactive.minMinutes, 100);
        expect(saved.proactive.maxMinutes, 120);
        expect(saved.maxHandoffRounds, 4);
        expect((await store.proactiveSchedule()).single.group.id, group.id);
      });
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
