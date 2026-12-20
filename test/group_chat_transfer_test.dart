import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:skytide/db.dart';
import 'package:skytide/group_chat.dart';
import 'package:skytide/group_chat_store.dart';
import 'package:skytide/group_chat_transfer.dart';
import 'package:skytide/group_mentions.dart';

import 'support/sqlite_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'group archives preserve media, mentions and sources without mixing scopes',
    () async {
      SharedPreferences.setMockInitialValues({});
      final bridge = SqliteBridge();
      await bridge.open();
      addTearDown(bridge.close);
      const channel = MethodChannel('skytide.data_transfer');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => 1024 * 1024 * 1024,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final db = DBManager();
      const bot = GroupMember('bot', '甲', '');
      await db.insertBot({'id': bot.id, 'name': bot.name});
      final store = GroupChatStore.instance;
      final original = await store.create([bot]);
      final target = await store.create([bot]);
      final docs = await getApplicationDocumentsDirectory();
      final attachment = await File(
        '${docs.path}/group-attachment.txt',
      ).writeAsString('example content');
      const body = '@甲 看附件';
      final messageId = await store.append(
        original.id,
        GroupMessage(
          null,
          '我',
          body,
          10,
          mentions: GroupMentionRoster([bot]).parse(body),
          attachment: GroupAttachment('file', attachment.path, '示例.txt'),
          sources: const [
            {'title': 'Example', 'url': 'https://example.com'},
          ],
        ),
      );
      expect(await store.message(target.id, messageId), isNull);
      final stored = (await store.history(original.id)).single;
      final promptEntry = jsonEncode(GroupTurn.historyEntry(stored));
      expect(promptEntry, contains('"reference":$messageId'));
      expect(promptEntry, isNot(contains(attachment.path)));
      final archive = await GroupChatTransfer(store).export(original.id);
      expect(archive.missingMedia, 0);
      expect(
        await GroupChatTransfer(store).import(target.id, archive.file.path),
        1,
      );
      final restored = (await store.history(target.id)).single;
      expect(restored.id, isNot(messageId));
      expect(restored.text, body);
      expect(restored.mentions.single.memberId, bot.id);
      expect(restored.sources.single['url'], 'https://example.com');
      expect(restored.attachment!.path, isNot(attachment.path));
      expect(
        await File(restored.attachment!.path).readAsString(),
        'example content',
      );
      expect((await store.history(original.id)).single.id, messageId);
      await expectLater(
        db.importBotChat(bot.id, archive.file.path),
        throwsFormatException,
      );
      final private = await File(
        '${docs.path}/private.json',
      ).writeAsString('{"format":"skytide.chat","version":2,"messages":[]}');
      await expectLater(
        GroupChatTransfer(store).import(target.id, private.path),
        throwsFormatException,
      );
      expect((await store.history(target.id)).single.id, restored.id);
    },
  );
}
