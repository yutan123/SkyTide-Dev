import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:skytide/db.dart';
import 'package:skytide/group_chat.dart';
import 'package:skytide/group_chat_store.dart';
import 'package:skytide/group_mentions.dart';
import 'package:skytide/theme.dart';
import 'package:skytide/ui_components.dart';
import 'package:skytide/ui_create_bot.dart';
import 'package:skytide/ui_group_chat.dart';

import 'support/sqlite_bridge.dart';

void main() {
  testWidgets(
    'creates and reopens a group, keeps bot identity, and clears only that group',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final bridge = SqliteBridge();
      final db = DBManager();
      final store = GroupChatStore.instance;
      GroupChat? other;
      await tester.runAsync(() async {
        await bridge.open();
        await db.insertBot({'id': 'a', 'name': '甲机器人', 'created_at': 1});
        await db.insertBot({'id': 'b', 'name': '乙机器人', 'created_at': 2});
        await db.setKV('user_name', '测试用户');
        await db.setKV('show_chat_avatar', 'false');
        other = await store.create([const GroupMember('b', '乙机器人', '')]);
        await store.append(
          other!.id,
          const GroupMessage('b', '乙机器人', '另一个群', 1),
        );
      });
      addTearDown(bridge.close);
      await tester.binding.setSurfaceSize(const Size(360, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        SkyTideThemeProvider(
          theme: TideTheme(),
          child: MaterialApp(
            navigatorKey: navigator,
            home: const Scaffold(body: CreateBotPage()),
          ),
        ),
      );

      Future<void> waitFor(Finder finder) async {
        for (var i = 0; i < 120; i++) {
          await tester.pump(const Duration(milliseconds: 35));
          if (finder.evaluate().isNotEmpty) return;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 12)),
          );
        }
        expect(finder, findsWidgets);
      }

      await tester.tap(find.text('新建群聊'));
      await waitFor(find.text('甲机器人'));
      expect(find.textContaining('继续 ·'), findsNothing);
      await tester.tap(find.text('甲机器人'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('继续 · 1'));
      await waitFor(find.byType(GroupChatPage));
      await waitFor(find.text('发条消息，或者让机器人先聊。'));
      final composer = find.byType(TextField);
      await tester.enterText(composer, '@');
      final suggestion = find.descendant(
        of: find.byType(GroupChatPage),
        matching: find.text('甲机器人'),
      );
      await waitFor(suggestion);
      await tester.tap(suggestion);
      await tester.pump();
      expect(tester.widget<TextField>(composer).controller!.text, '@甲机器人 ');
      expect(suggestion, findsNothing);
      await tester.enterText(composer, '');
      expect(tester.takeException(), isNull);
      final group = await tester.runAsync(() async {
        final group = (await store.groups()).first;
        expect(group.memberIds, ['a']);
        expect(group.handoff, isTrue);
        await store.append(
          group.id,
          const GroupMessage(
            null,
            '测试用户',
            '@甲机器人 自己的发言',
            3,
            mentions: [GroupMention(0, 5, 'a')],
          ),
        );
        await store.append(
          group.id,
          const GroupMessage('a', '甲机器人', '机器人的发言', 4),
        );
        expect(await store.lastSpeaker(group.id), 'a');
        expect(await db.getChatHistory('a'), isEmpty);
        return group;
      });

      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      navigator.currentState!.push<void>(
        MaterialPageRoute(builder: (_) => GroupChatPage(group: group!)),
      );
      await waitFor(find.text('机器人的发言'));
      final bubble = tester.widget<SelectableText>(
        find.byWidgetPredicate(
          (widget) =>
              widget is SelectableText &&
              widget.textSpan?.toPlainText() == '@甲机器人 自己的发言',
        ),
      );
      final mentionSpan = bubble.textSpan!.children!.first;
      expect((mentionSpan as TextSpan).text, '@甲机器人');
      expect(mentionSpan.style?.color, const Color(0xff154fb0));
      expect(find.text('甲机器人'), findsOneWidget);
      expect(find.text('测试用户'), findsNothing);
      expect(find.byType(SkyTideAvatar), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byTooltip('群聊设置'));
      await waitFor(find.text('删除聊天记录'));
      await tester.ensureVisible(find.text('删除聊天记录'));
      await tester.tap(find.text('删除聊天记录'));
      await waitFor(find.text('删除聊天记录？'));
      await tester.tap(find.text('删除'));
      await tester.runAsync(() async {
        for (var i = 0; i < 80; i++) {
          if ((await store.history(group!.id)).isEmpty) break;
          await Future<void>.delayed(const Duration(milliseconds: 15));
        }
        expect(await store.history(group!.id), isEmpty);
        expect((await store.history(other!.id)).single.text, '另一个群');
        expect((await store.get(group.id))!.memberIds, ['a']);
      });
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
