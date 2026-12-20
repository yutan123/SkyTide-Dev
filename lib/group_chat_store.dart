import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import 'db.dart';
import 'group_chat.dart';
import 'group_mentions.dart';

class GroupChat {
  const GroupChat({
    required this.id,
    required this.name,
    required this.memberIds,
    this.avatar = '',
    this.handoff = true,
  });

  factory GroupChat.fromRow(Map<String, Object?> row) => GroupChat(
    id: row['id'] as int,
    name: row['name'] as String,
    memberIds: (jsonDecode(row['members'] as String) as List).cast<String>(),
    avatar: row['avatar'] as String,
    handoff: row['handoff'] == 1,
  );

  String get scopedId => 'group:$id';
  final int id;
  final String name, avatar;
  final List<String> memberIds;
  final bool handoff;
}

class GroupChatStore {
  const GroupChatStore(this.database);
  final Future<Database> Function() database;
  static final instance = GroupChatStore(() => DBManager().database);
  static final revision = ValueNotifier(0);
  static const mediaDirectory = 'group_chat_media';
  static const groupsTable = 'group_chats';
  static const messagesTable = 'group_chat_messages';

  static Future<void> ensureSchema(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS group_chats (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        avatar TEXT NOT NULL DEFAULT '',
        members TEXT NOT NULL,
        handoff INTEGER NOT NULL DEFAULT 0
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS group_chat_messages (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        group_id INTEGER NOT NULL REFERENCES group_chats(id) ON DELETE CASCADE,
        sender_id TEXT,
        sender_name TEXT NOT NULL,
        body TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        mentions_json TEXT NOT NULL DEFAULT '[]'
      )
    ''');
    final columns = await db.rawQuery('PRAGMA table_info(group_chat_messages)');
    if (!columns.any((column) => column['name'] == 'mentions_json')) {
      await db.execute(
        "ALTER TABLE group_chat_messages ADD COLUMN mentions_json TEXT NOT NULL DEFAULT '[]'",
      );
    }
    for (final column in ['attachment_json', 'sources_json']) {
      if (!columns.any((entry) => entry['name'] == column)) {
        await db.execute(
          "ALTER TABLE group_chat_messages ADD COLUMN $column TEXT",
        );
      }
    }
    await db.execute('''
      CREATE INDEX IF NOT EXISTS group_chat_messages_history
      ON group_chat_messages (group_id, id DESC)
    ''');
  }

  Future<List<GroupChat>> groups() async => (await (await database()).query(
    groupsTable,
    orderBy: 'id DESC',
  )).map(GroupChat.fromRow).toList();

  Future<GroupChat?> get(int id) async {
    final rows = await (await database()).query(
      groupsTable,
      where: 'id = ?',
      whereArgs: [id],
    );
    return rows.isEmpty ? null : GroupChat.fromRow(rows.single);
  }

  Future<GroupChat> create(List<GroupMember> members) async {
    final unique = <String, GroupMember>{for (final m in members) m.id: m};
    if (unique.isEmpty) throw ArgumentError('请至少选择一位机器人');
    final name = unique.length == 1 ? '${unique.values.first.name}的群聊' : '新群聊';
    final id = await (await database()).insert(groupsTable, {
      'name': name,
      'members': jsonEncode(unique.keys.toList()),
      'handoff': 1,
    });
    revision.value++;
    return GroupChat(id: id, name: name, memberIds: unique.keys.toList());
  }

  Future<void> update(GroupChat group) async {
    final ids = group.memberIds.toSet();
    if (ids.isEmpty || group.name.trim().isEmpty) {
      throw ArgumentError('群名不能为空，且至少保留一位机器人');
    }
    await (await database()).update(
      groupsTable,
      {
        'name': group.name.trim(),
        'avatar': group.avatar,
        'members': jsonEncode(ids.toList()),
        'handoff': group.handoff ? 1 : 0,
      },
      where: 'id = ?',
      whereArgs: [group.id],
    );
    revision.value++;
  }

  Future<List<GroupMessage>> history(int groupId, {int limit = 60}) async {
    final rows = await (await database()).query(
      messagesTable,
      where: 'group_id = ?',
      whereArgs: [groupId],
      orderBy: 'id DESC',
      limit: limit,
    );
    return rows.reversed.map(_messageFromRow).toList();
  }

  static GroupMessage _messageFromRow(Map<String, Object?> row) => GroupMessage(
    row['sender_id'] as String?,
    row['sender_name'] as String,
    row['body'] as String,
    row['created_at'] as int,
    id: row['id'] as int,
    attachment: GroupAttachment.decode(
      jsonDecode(row['attachment_json'] as String? ?? 'null'),
    ),
    sources: (jsonDecode(row['sources_json'] as String? ?? '[]') as List)
        .map((source) => Map<String, String>.from(source as Map))
        .toList(),
    mentions: GroupMention.decode(
      jsonDecode(row['mentions_json'] as String),
      row['body'] as String,
    ),
  );

  Future<List<GroupMessage>> contextHistory(int groupId, int budget) async {
    final db = await database();
    final found = <GroupMessage>[];
    int? before;
    var cost = 0;
    var hasUser = false;
    while (true) {
      final rows = await db.query(
        messagesTable,
        where: before == null ? 'group_id = ?' : 'group_id = ? AND id < ?',
        whereArgs: [groupId, if (before != null) before],
        orderBy: 'id DESC',
        limit: 64,
      );
      if (rows.isEmpty) break;
      for (final row in rows) {
        if (cost >= budget) {
          // Preserve the user anchor without paging through older bot-only chat.
          if (!hasUser) {
            final users = await db.query(
              messagesTable,
              where: 'group_id = ? AND sender_id IS NULL AND id <= ?',
              whereArgs: [groupId, row['id']],
              orderBy: 'id DESC',
              limit: 1,
            );
            if (users.isNotEmpty) found.add(_messageFromRow(users.single));
          }
          return found.reversed.toList();
        }
        final message = _messageFromRow(row);
        found.add(message);
        cost += estimateTokens(jsonEncode(GroupTurn.historyEntry(message)));
        hasUser = hasUser || message.isUser;
      }
      before = rows.last['id'] as int;
    }
    return found.reversed.toList();
  }

  Future<String?> lastSpeaker(int groupId) async {
    final rows = await (await database()).query(
      messagesTable,
      columns: ['sender_id'],
      where: 'group_id = ? AND sender_id IS NOT NULL',
      whereArgs: [groupId],
      orderBy: 'id DESC',
      limit: 1,
    );
    return rows.isEmpty ? null : rows.single['sender_id'] as String;
  }

  static Map<String, Object?> messageRow(int groupId, GroupMessage message) => {
    'group_id': groupId,
    'sender_id': message.senderId,
    'sender_name': message.senderName,
    'body': message.text,
    'created_at': message.time,
    'mentions_json': jsonEncode(
      message.mentions.map((m) => m.toJson()).toList(),
    ),
    'attachment_json': message.attachment == null
        ? null
        : jsonEncode(message.attachment!.toJson()),
    'sources_json': jsonEncode(message.sources),
  };

  Future<int> append(int groupId, GroupMessage message) async {
    return (await database()).transaction((txn) async {
      final groups = await txn.query(
        groupsTable,
        columns: ['id'],
        where: 'id = ?',
        whereArgs: [groupId],
      );
      if (groups.isEmpty) throw StateError('群聊不存在');
      return txn.insert(messagesTable, messageRow(groupId, message));
    });
  }

  Future<GroupMessage?> message(int groupId, int id) async {
    final rows = await (await database()).query(
      messagesTable,
      where: 'group_id = ? AND id = ?',
      whereArgs: [groupId, id],
    );
    return rows.isEmpty ? null : _messageFromRow(rows.single);
  }

  Future<void> clear(int groupId) async {
    await (await database()).delete(
      messagesTable,
      where: 'group_id = ?',
      whereArgs: [groupId],
    );
  }
}
