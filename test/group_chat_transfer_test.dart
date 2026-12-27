import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:skytide/db.dart';
import 'package:skytide/audio_recognition.dart';
import 'package:skytide/chat_plugin_card_data.dart';
import 'package:skytide/chat_motion_photo.dart';
import 'package:skytide/group_chat.dart';
import 'package:skytide/group_chat_store.dart';
import 'package:skytide/group_chat_transfer.dart';
import 'package:skytide/group_mentions.dart';

import 'support/sqlite_bridge.dart';
import 'support/motion_photo_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'group archives preserve media, mentions, cards and sources without mixing scopes',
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
      final card = encodePluginMessageCard({
        'title': '卡片',
        'color': '#123456',
        'body': '群聊卡片正文',
      });
      await store.append(
        original.id,
        GroupMessage(bot.id, bot.name, '卡片', 11, cardJson: card),
      );
      final audio = await File('${docs.path}/clip.wav').writeAsBytes([1, 2, 3]);
      await store.append(
        original.id,
        GroupMessage(
          null,
          '我',
          '请听附件',
          12,
          attachment: GroupAttachment('audio', audio.path, 'clip.wav'),
          audioRecognition: AudioRecognition.parseHearingResponse(
            '{"transcript":"","tone":"","emotion":"","sound":"听到两声短促的笑声"}',
          ),
        ),
      );
      final live = await File(
        '${docs.path}/motion.jpg',
      ).writeAsBytes(legacyMotionJpeg(motionClip()));
      await store.append(
        original.id,
        GroupMessage(
          null,
          '我',
          '',
          13,
          attachment: GroupAttachment(
            chatLivePhotoType,
            live.path,
            'motion.jpg',
            batch: 'first-batch',
          ),
        ),
      );
      final archive = await GroupChatTransfer(store).export(original.id);
      expect(archive.missingMedia, 0);
      expect(
        await GroupChatTransfer(store).import(target.id, archive.file.path),
        4,
      );
      final restoredMessages = await store.history(target.id);
      final restored = restoredMessages.first;
      expect(restoredMessages[1].cardJson, card);
      final restoredLive = restoredMessages.last;
      expect(restoredLive.attachment!.batch, 'first-batch');
      expect(restoredLive.attachment!.kind, chatLivePhotoType);
      expect(restoredLive.attachment!.path, isNot(live.path));
      expect(
        await ChatMotionPhoto.inspect(restoredLive.attachment!.path),
        isNotNull,
      );
      expect(GroupTurn.historyEntry(restoredLive)['attachment'], {
        'kind': chatLivePhotoType,
        'name': 'motion.jpg',
        'reference': livePhotoReference(restoredLive.id!, group: true),
      });
      final restoredAudio = restoredMessages[2];
      expect(restoredAudio.attachment!.kind, 'audio');
      expect(await File(restoredAudio.attachment!.path).readAsBytes(), [
        1,
        2,
        3,
      ]);
      final audioContext = GroupTurn.historyEntry(restoredAudio);
      expect(audioContext, isNot(contains('audio_transcript')));
      expect(audioContext['audio_cues'], {'sound': '听到两声短促的笑声'});
      expect(audioContext['attachment'], isNot(contains('reference')));
      expect(
        GroupTurn.historyEntry(restoredAudio, includeAudioCues: false),
        isNot(contains('audio_cues')),
      );
      expect(restored.id, isNot(messageId));
      expect(restored.text, body);
      expect(restored.mentions.single.memberId, bot.id);
      expect(restored.sources.single['url'], 'https://example.com');
      expect(restored.attachment!.path, isNot(attachment.path));
      expect(
        await File(restored.attachment!.path).readAsString(),
        'example content',
      );
      expect((await store.history(original.id)).first.id, messageId);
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
      expect((await store.history(target.id)).first.id, restored.id);
    },
  );
}
