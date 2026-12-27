import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:skytide/db.dart';
import 'package:skytide/chat_look_widgets.dart';
import 'package:skytide/chat_message_content_widgets.dart';
import 'package:skytide/chat_room_components.dart';
import 'package:skytide/chat_room_header.dart';
import 'package:skytide/chat_shared_media.dart';
import 'package:skytide/chat_video.dart';
import 'package:skytide/group_chat.dart';
import 'package:skytide/group_chat_store.dart';
import 'package:skytide/group_mentions.dart';
import 'package:skytide/theme.dart';
import 'package:skytide/tide_glass_island.dart';
import 'package:skytide/conversation_list_card.dart';
import 'package:skytide/ui_components.dart';
import 'package:skytide/ui_create_bot.dart';
import 'package:skytide/ui_chat_list.dart';
import 'package:skytide/ui_group_chat.dart';

import 'support/sqlite_bridge.dart';

Future<void> waitFor(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 120; i++) {
    await tester.pump(const Duration(milliseconds: 35));
    if (finder.evaluate().isNotEmpty) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 12)),
    );
  }
  expect(finder, findsWidgets);
}

void main() {
  testWidgets('legacy group rows keep their data and gain card settings', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final bridge = SqliteBridge();
    await tester.runAsync(() => bridge.open());
    addTearDown(bridge.close);
    await tester.runAsync(() async {
      await bridge.execute('''
        CREATE TABLE group_chats (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          name TEXT NOT NULL,
          avatar TEXT NOT NULL DEFAULT '',
          members TEXT NOT NULL,
          handoff INTEGER NOT NULL DEFAULT 0
        )
      ''');
      await bridge.execute(
        'INSERT INTO group_chats (id, name, avatar, members, handoff) VALUES (?, ?, ?, ?, ?)',
        [1, '旧群聊', 'avatar.png', '["a","b"]', 1],
      );
      final store = GroupChatStore.instance;
      final card = (await store.cards()).single;
      expect(card.group.name, '旧群聊');
      expect(card.group.avatar, 'avatar.png');
      expect(card.group.memberIds, ['a', 'b']);
      expect(card.group.handoff, isTrue);
      expect(card.group.disabled, isFalse);
      expect(card.group.pinned, isFalse);
      expect(card.group.background, isNull);
      final other = await store.create(const [GroupMember('a', 'A', '')]);
      await store.setBackground(1, '/group-wallpaper.png');
      expect((await store.get(1))!.background, '/group-wallpaper.png');
      expect((await store.get(other.id))!.background, isNull);
      await store.setBackground(1, null);
      expect((await store.get(1))!.background, isNull);
      expect(card.lastTime, 0);
      await store.setPinned(1, true);
      await store.setDisabled(1, true);
      expect((await store.get(1))!.pinned, isTrue);
      expect((await store.get(1))!.disabled, isTrue);
    });
  });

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
      await tester.binding.setSurfaceSize(const Size(360, 1024));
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

      Future<void> wait(Finder finder) => waitFor(tester, finder);

      await tester.tap(find.text('新建群聊'));
      await wait(find.text('甲机器人'));
      expect(find.textContaining('继续 ·'), findsNothing);
      await tester.tap(find.text('甲机器人'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('继续 · 1'));
      await wait(find.byType(GroupChatPage));
      await wait(find.text('发条消息，开始群聊。'));
      expect(find.byType(SkyTideRoomHeader), findsOneWidget);
      expect(find.byType(SkyTideComposerIsland), findsOneWidget);
      expect(find.text('让机器人聊'), findsNothing);
      final mentionButton = find.byTooltip('提及机器人');
      await tester.tap(mentionButton);
      await tester.pump();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '@',
      );
      final composer = find.byType(TextField);
      await tester.enterText(composer, '@');
      final suggestion = find.descendant(
        of: find.byType(GroupChatPage),
        matching: find.text('甲机器人'),
      );
      await wait(suggestion);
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
      await wait(find.text('机器人的发言', findRichText: true));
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
      expect(find.byType(SkyTideChatBubble), findsNWidgets(2));
      expect(tester.takeException(), isNull);

      await tester.runAsync(() async {
        for (final media in const [
          GroupAttachment('image', 'missing.png', '图片'),
          GroupAttachment('video', 'missing.mp4', '视频'),
          GroupAttachment('file', 'missing.pdf', '文档'),
        ]) {
          await store.append(
            group!.id,
            GroupMessage('a', '甲机器人', '', 5, attachment: media),
          );
        }
        await store.append(
          group!.id,
          const GroupMessage(
            'a',
            '甲机器人',
            '卡片标题',
            6,
            cardJson:
                '{"title":"卡片标题","body":"卡片内容","prompt":"填进输入框","actionLabel":"填写"}',
          ),
        );
      });
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      navigator.currentState!.push<void>(
        MaterialPageRoute(builder: (_) => GroupChatPage(group: group!)),
      );
      await wait(find.text('卡片标题'));
      await tester.pumpAndSettle();
      expect(find.byType(ChatPluginMessageCard), findsOneWidget);
      expect(find.byType(ChatPhotoMessage), findsOneWidget);
      expect(find.byType(ChatVideoCard), findsOneWidget);
      expect(find.byType(ChatFileBubble), findsOneWidget);
      await tester.tap(find.text('填写'));
      await tester.pump();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '填进输入框',
      );

      await tester.tap(find.byTooltip('群聊设置'));
      await wait(find.text('删除聊天记录'));
      await tester.ensureVisible(find.text('删除聊天记录'));
      await tester.tap(find.text('删除聊天记录'));
      await wait(find.text('删除聊天记录？'));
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

  testWidgets('group cards mix with bots and share their long-press controls', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final bridge = SqliteBridge();
    final db = DBManager();
    final store = GroupChatStore.instance;
    final group = (await tester.runAsync(() async {
      await bridge.open();
      await db.insertBot({'id': 'a', 'name': '甲机器人', 'created_at': 100});
      await db.insertBot({'id': 'b', 'name': '乙机器人', 'created_at': 300});
      final group = await store.create([const GroupMember('a', '甲机器人', '')]);
      await store.append(
        group.id,
        const GroupMessage('a', '甲机器人', '群消息预览', 200),
      );
      return group;
    }))!;
    addTearDown(bridge.close);
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      SkyTideThemeProvider(
        theme: TideTheme(),
        child: MaterialApp(navigatorKey: navigator, home: const ChatListPage()),
      ),
    );
    Future<void> wait(Finder finder) => waitFor(tester, finder);
    final groupCard = find.text(group.name);
    final newerBot = find.text('乙机器人');
    final olderBot = find.text('甲机器人');
    await wait(find.text('群消息预览'));
    expect(find.textContaining('位机器人'), findsNothing);
    expect(
      tester.getTopLeft(newerBot).dy,
      lessThan(tester.getTopLeft(groupCard).dy),
    );
    expect(
      tester.getTopLeft(groupCard).dy,
      lessThan(tester.getTopLeft(olderBot).dy),
    );

    Future<void> cardAction(String label, {Finder? card}) async {
      await tester.longPress(card ?? groupCard);
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    Future<void> untilStored(bool Function(GroupChat?) matches) async {
      await tester.runAsync(() async {
        for (var i = 0; i < 100; i++) {
          if (matches(await store.get(group.id))) return;
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        fail('Group change was not saved');
      });
    }

    await cardAction('置顶');
    await untilStored((g) => g?.pinned == true);
    await wait(find.byIcon(Icons.push_pin_rounded));
    expect(
      tester.getTopLeft(groupCard).dy,
      lessThan(tester.getTopLeft(newerBot).dy),
    );
    await cardAction('禁用群聊');
    await untilStored((g) => g?.disabled == true);
    await tester.tap(groupCard);
    await wait(find.text('群聊已禁用，可长按群聊卡片重新启用'));
    expect(find.byType(SkyTideComposerIsland), findsNothing);
    await tester.runAsync(() async {
      await expectLater(
        store.append(group.id, const GroupMessage('a', '甲机器人', '不应发送', 400)),
        throwsStateError,
      );
      expect((await db.getBotById('a'))!['is_disabled'], isNot(1));
    });
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    await cardAction('启用群聊');
    await untilStored((g) => g?.disabled == false);
    await tester.tap(groupCard);
    await wait(find.byType(SkyTideComposerIsland));
    await tester.tap(find.byTooltip('群聊设置'));
    final editAvatar = find.byTooltip('更换群聊头像');
    await wait(editAvatar);
    await tester.tap(find.text('聊天背景图'));
    await wait(find.text('恢复全局'));
    await wait(find.byType(CheckboxListTile));
    expect(find.byType(CheckboxListTile), findsOneWidget);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, '群聊名字'), '新群名');
    await tester.tap(find.text('群聊成员'));
    await wait(find.text('可邀请的机器人'));
    await tester.pumpAndSettle();
    final memberA = find.byKey(const ValueKey('group-member:a'));
    final memberB = find.byKey(const ValueKey('group-member:b'));
    for (final member in [memberA, memberB]) {
      expect(
        find.descendant(
          of: member,
          matching: find.byType(ConversationListCard),
        ),
        findsOneWidget,
      );
    }
    Finder action(Finder member, String label) => find.descendant(
      of: member,
      matching: find.widgetWithText(TideGlassIsland, label),
    );
    expect(
      tester.widget<TideGlassIsland>(action(memberA, '踢出')).onPressed,
      isNull,
    );
    await tester.tap(action(memberB, '邀请'));
    await wait(action(memberB, '踢出'));
    await tester.tap(action(memberA, '踢出'));
    await wait(action(memberA, '邀请'));
    await untilStored((g) => g?.memberIds.join() == 'b');
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.text('保存'), findsNothing);
    await untilStored(
      (g) =>
          g?.name == '新群名' && g?.pinned == true && g?.memberIds.join() == 'b',
    );
    await tester.tap(find.byTooltip('Back'));
    await wait(
      find
          .descendant(
            of: find.byType(GroupChatPage),
            matching: find.text('新群名'),
          )
          .hitTestable(),
    );
    await wait(find.byTooltip('群聊设置').hitTestable());
    await tester.tap(find.byTooltip('群聊设置').hitTestable());
    await wait(editAvatar);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.scrollUntilVisible(
      find.text('解散群聊'),
      140,
      scrollable: find.ancestor(
        of: editAvatar,
        matching: find.byType(Scrollable),
      ),
    );
    await tester.ensureVisible(find.text('解散群聊'));
    await wait(find.text('解散群聊').hitTestable());
    await tester.tap(find.text('解散群聊').hitTestable());
    await wait(find.text('解散群聊？'));
    await tester.tap(find.text('解散'));
    await untilStored((g) => g == null);
    await wait(olderBot.hitTestable());
    for (
      var i = 0;
      i < 120 && find.byType(GroupChatPage).evaluate().isNotEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 35));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 12)),
      );
    }
    expect(find.byType(GroupChatPage), findsNothing);
    expect(find.text('新群名'), findsNothing);
    await tester.runAsync(() async {
      expect(await store.history(group.id), isEmpty);
      expect(await db.getBotById('a'), isNotNull);
      expect(await db.getBotById('b'), isNotNull);
      await store.create([const GroupMember('b', '乙机器人', '')]);
    });
    final removable = find.text('乙机器人的群聊');
    await wait(removable.hitTestable());
    await cardAction('删除群聊', card: removable);
    await wait(find.text('解散群聊？'));
    await tester.tap(find.text('解散'));
    await tester.runAsync(() async {
      for (var i = 0; i < 100; i++) {
        if ((await store.groups()).isEmpty) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(await store.groups(), isEmpty);
    });
    for (var i = 0; i < 120 && removable.evaluate().isNotEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 35));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 12)),
      );
    }
    expect(removable, findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
