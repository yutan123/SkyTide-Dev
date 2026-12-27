import 'chat_plugin_card_data.dart';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'data_transfer.dart';
import 'group_chat.dart';
import 'audio_recognition.dart';
import 'group_chat_store.dart';
import 'group_mentions.dart';
import 'json_records.dart';
import 'transfer_media.dart';

class GroupChatTransfer {
  const GroupChatTransfer(this.store);
  final GroupChatStore store;
  static const format = 'skytide.group-chat';

  Future<({String fileName, File file, int missingMedia})> export(
    int groupId,
  ) async {
    final db = await store.database();
    final work = await DataTransfer.workspace();
    try {
      final fileName =
          'skytide_group_${groupId}_${DateTime.now().millisecondsSinceEpoch}.zip';
      final archive = File(p.join(work.path, fileName));
      final json = File(p.join(work.path, 'chat_history.json'));
      final files = {'chat_history.json': json.path};
      final transfer = TransferMedia(
        await getApplicationDocumentsDirectory(),
        await getTemporaryDirectory(),
        files,
      );
      final sink = json.openWrite();
      try {
        sink.write('{"format":"$format","version":1,"messages":[');
        await db.transaction((txn) async {
          final group = await txn.query(
            GroupChatStore.groupsTable,
            columns: ['id'],
            where: 'id = ?',
            whereArgs: [groupId],
          );
          if (group.isEmpty) throw StateError('群聊不存在');
          var lastId = 0;
          while (true) {
            final rows = await txn.query(
              GroupChatStore.messagesTable,
              where: 'group_id = ? AND id > ?',
              whereArgs: [groupId, lastId],
              orderBy: 'id ASC',
              limit: 100,
            );
            if (rows.isEmpty) break;
            for (final row in rows) {
              final data = Map<String, Object?>.from(row)
                ..remove('id')
                ..remove('group_id');
              if (data['attachment_json'] case final String attachment) {
                final media = GroupAttachment.decode(jsonDecode(attachment));
                if (media != null) {
                  final mapped = await transfer.mapPath(media.path);
                  data['attachment_json'] = mapped == media.path
                      ? null
                      : jsonEncode({
                          ...media.toJson(),
                          'path': 'media/$mapped',
                        });
                }
              }
              if (lastId != 0) sink.write(',');
              sink.write(jsonEncode(data));
              lastId = row['id'] as int;
            }
            await sink.flush();
          }
        });
        sink.write(']}');
        await sink.flush();
      } finally {
        await sink.close();
      }
      await DataTransfer.ensureSpace(
        work,
        await DataTransfer.totalBytes(files.values),
      );
      await DataTransfer.zip(archive.path, files);
      return (
        fileName: fileName,
        file: archive,
        missingMedia: transfer.missingReferences,
      );
    } catch (_) {
      await work.delete(recursive: true);
      rethrow;
    }
  }

  Future<int> import(
    int groupId,
    String path,
  ) => DataTransfer.exclusive(() async {
    final work = await DataTransfer.workspace();
    Directory? destination;
    var committed = false;
    try {
      var json = File(path);
      final signature = await json
          .openRead(0, 2)
          .expand((bytes) => bytes)
          .toList();
      if (signature.length == 2 &&
          signature[0] == 0x50 &&
          signature[1] == 0x4b) {
        await DataTransfer.extract(path, work.path);
        json = File(p.join(work.path, 'chat_history.json'));
      }
      if (!await json.exists()) throw const FormatException('未找到群聊记录');
      Object? kind, version;
      var messages = false;
      await for (final record in JsonRecords.read(json)) {
        if (record.key == 'format') kind = record.value;
        if (record.key == 'version') version = record.value;
        if (record.key == 'messages') messages = true;
      }
      if (kind != format || version != 1 || !messages) {
        throw const FormatException('请选择 SkyTide 导出的群聊记录');
      }

      final extracted = Directory(p.join(work.path, 'media'));
      if (await extracted.exists()) {
        final docs = await getApplicationDocumentsDirectory();
        final parent = Directory(
          p.join(docs.path, GroupChatStore.mediaDirectory, '$groupId'),
        );
        await parent.create(recursive: true);
        final receiving = await parent.createTemp('import_');
        destination = receiving;
        await DataTransfer.ensureSpace(
          receiving,
          await DataTransfer.directoryBytes(extracted),
        );
        await DataTransfer.copyDirectory(extracted, receiving);
      }
      final db = await store.database();
      final count = await db.transaction((txn) async {
        final groups = await txn.query(
          GroupChatStore.groupsTable,
          where: 'id = ?',
          whereArgs: [groupId],
        );
        if (groups.isEmpty) throw StateError('群聊不存在');
        final members = GroupChat.fromRow(groups.single).memberIds.toSet();
        await txn.delete(
          GroupChatStore.messagesTable,
          where: 'group_id = ?',
          whereArgs: [groupId],
        );
        var inserted = 0;
        await for (final record in JsonRecords.read(json)) {
          if (record.key != 'messages' || !record.element) continue;
          final row = record.value;
          if (row is! Map ||
              row['body'] is! String ||
              row['sender_name'] is! String ||
              row['created_at'] is! int ||
              (row['sender_id'] != null && row['sender_id'] is! String)) {
            throw const FormatException('群聊消息格式无效');
          }
          final body = row['body'] as String;
          final sender = row['sender_id'] as String?;
          final encodedCard = row['card_json'];
          String? cardJson;
          if (encodedCard is String) {
            final card = jsonDecode(encodedCard);
            if (card is! Map<String, dynamic>) {
              throw const FormatException('群聊卡片格式无效');
            }
            cardJson = encodePluginMessageCard(card);
          }
          var attachment = GroupAttachment.decode(
            jsonDecode(row['attachment_json'] as String? ?? 'null'),
          );
          if (attachment != null) {
            final original = attachment.path;
            final root = destination;
            final mapped = root == null || !original.startsWith('media/')
                ? original
                : await ImportedMedia(root).mapPath(original);
            // Never import a raw local path or a reference into another conversation.
            attachment = mapped == original
                ? null
                : attachment.withPath(mapped);
          }
          final message = GroupMessage(
            sender == null || members.contains(sender)
                ? sender
                : 'imported-member',
            row['sender_name'] as String,
            body,
            row['created_at'] as int,
            mentions: GroupMention.decode(
              jsonDecode(row['mentions_json'] as String? ?? '[]'),
              body,
            ).where((mention) => members.contains(mention.memberId)).toList(),
            attachment: attachment,
            cardJson: cardJson,
            audioRecognition: sender == null
                ? AudioRecognition.fromStorage(row['audio_recognition_json'])
                : null,
            sources:
                (jsonDecode(row['sources_json'] as String? ?? '[]') as List)
                    .map((source) => Map<String, String>.from(source as Map))
                    .toList(),
          );
          await txn.insert(
            GroupChatStore.messagesTable,
            GroupChatStore.messageRow(groupId, message),
          );
          inserted++;
        }
        return inserted;
      });
      committed = true;
      GroupChatStore.revision.value++;
      return count;
    } finally {
      if (!committed && destination != null)
        await destination.delete(recursive: true);
      await work.delete(recursive: true);
    }
  });
}
