import 'dart:convert';
import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import 'db.dart';
import 'group_chat.dart';
import 'audio_recognition.dart';
import 'group_mentions.dart';

class GroupChat {
  const GroupChat({
    required this.id,
    required this.name,
    required this.memberIds,
    this.avatar = '',
    this.background,
    this.handoff = true,
    this.pinned = false,
    this.disabled = false,
    this.createdAt = 0,
    this.proactive = const GroupProactivePolicy(),
    this.maxHandoffRounds = 3,
    this.handoffRoundsUsed = 0,
  });

  factory GroupChat.fromRow(Map<String, Object?> row) => GroupChat(
    id: row['id'] as int,
    name: row['name'] as String,
    memberIds: (jsonDecode(row['members'] as String) as List).cast<String>(),
    avatar: row['avatar'] as String,
    background: row['chat_background'] as String?,
    handoff: row['handoff'] == 1,
    pinned: row['is_pinned'] == 1,
    disabled: row['is_disabled'] == 1,
    createdAt: (row['created_at'] as int?) ?? 0,
    proactive: GroupProactivePolicy(
      enabled: row['proactive_enabled'] == 1,
      minMinutes: (row['proactive_min'] as int?) ?? 60,
      maxMinutes: (row['proactive_max'] as int?) ?? 90,
    ),
    maxHandoffRounds: (row['max_handoff_rounds'] as int?) ?? 3,
    handoffRoundsUsed: (row['handoff_rounds_used'] as int?) ?? 0,
  );

  String get scopedId => 'group:$id';
  final int id;
  final String name, avatar;
  final String? background;
  final List<String> memberIds;
  final bool handoff;
  final bool pinned, disabled;
  final int createdAt;
  final GroupProactivePolicy proactive;
  final int maxHandoffRounds, handoffRoundsUsed;
  bool get canHandoff =>
      handoff && !disabled && handoffRoundsUsed < maxHandoffRounds;
}

typedef GroupChatCardData = ({GroupChat group, int lastTime, String preview});

class GroupChatStore {
  const GroupChatStore(this.database);
  final Future<Database> Function() database;
  static final instance = GroupChatStore(() => DBManager().database);
  static final revision = ValueNotifier(0);
  static final scheduleRevision = ValueNotifier(0);
  static final _messageChanges = StreamController<int>.broadcast(sync: true);
  static Stream<int> get messageChanges => _messageChanges.stream;
  static const maxRoundSetting = 999;
  static const mediaDirectory = 'group_chat_media';
  static const groupsTable = 'group_chats';
  static const messagesTable = 'group_chat_messages';

  static Future<void> ensureSchema(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS group_chats (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        avatar TEXT NOT NULL DEFAULT '',
        chat_background TEXT,
        members TEXT NOT NULL,
        handoff INTEGER NOT NULL DEFAULT 0,
        is_pinned INTEGER NOT NULL DEFAULT 0,
        is_disabled INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL DEFAULT 0
      )
    ''');
    final groupColumns = await db.rawQuery('PRAGMA table_info(group_chats)');
    if (!groupColumns.any((entry) => entry['name'] == 'chat_background')) {
      await db.execute(
        'ALTER TABLE group_chats ADD COLUMN chat_background TEXT',
      );
    }
    const defaults = {
      'is_pinned': 0,
      'is_disabled': 0,
      'created_at': 0,
      'proactive_enabled': 0,
      'proactive_min': 60,
      'proactive_max': 90,
      'proactive_due_at': 0,
      'max_handoff_rounds': 3,
      'handoff_rounds_used': 0,
    };
    for (final column in defaults.entries) {
      if (!groupColumns.any((entry) => entry['name'] == column.key)) {
        await db.execute(
          'ALTER TABLE group_chats ADD COLUMN ${column.key} INTEGER NOT NULL DEFAULT ${column.value}',
        );
      }
    }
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
    for (final column in [
      'attachment_json',
      'sources_json',
      'card_json',
      'audio_recognition_json',
    ]) {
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

  Future<List<GroupChatCardData>> cards() async =>
      (await (await database()).rawQuery('''
        SELECT g.*, m.body AS last_body, m.created_at AS last_time,
               m.attachment_json AS last_attachment
        FROM group_chats g
        LEFT JOIN group_chat_messages m ON m.id = (
          SELECT id FROM group_chat_messages WHERE group_id = g.id
          ORDER BY id DESC LIMIT 1
        )
        ORDER BY g.id DESC
      ''')).map<GroupChatCardData>((row) {
        final group = GroupChat.fromRow(row);
        final text = (row['last_body'] as String? ?? '').trim();
        return (
          group: group,
          lastTime: (row['last_time'] as int?) ?? group.createdAt,
          preview: text.isNotEmpty
              ? text
              : row['last_attachment'] != null
              ? '[附件]'
              : '点击开始对话',
        );
      }).toList();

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
    final createdAt = DateTime.now().millisecondsSinceEpoch;
    final id = await (await database()).insert(groupsTable, {
      'name': name,
      'members': jsonEncode(unique.keys.toList()),
      'handoff': 1,
      'created_at': createdAt,
    });
    revision.value++;
    return GroupChat(
      id: id,
      name: name,
      memberIds: unique.keys.toList(),
      createdAt: createdAt,
    );
  }

  Future<void> update(GroupChat group) async {
    final ids = group.memberIds.toSet();
    if (ids.isEmpty || group.name.trim().isEmpty) {
      throw ArgumentError('群名不能为空，且至少保留一位机器人');
    }
    await _update(group.id, {
      'name': group.name.trim(),
      'avatar': group.avatar,
      'members': jsonEncode(ids.toList()),
      'handoff': group.handoff ? 1 : 0,
    });
  }

  Future<void> setBackground(int id, String? path) =>
      _update(id, {'chat_background': path});

  Future<void> setPinned(int id, bool value) =>
      _update(id, {'is_pinned': value ? 1 : 0});

  Future<void> setDisabled(int id, bool value) async {
    await _update(id, {'is_disabled': value ? 1 : 0});
    scheduleRevision.value++;
  }

  Future<void> updateProfile(
    int id, {
    String? name,
    String? avatar,
    bool? handoff,
    GroupProactivePolicy? proactive,
    int? maxHandoffRounds,
  }) async {
    if (name != null && name.trim().isEmpty) throw ArgumentError('群名不能为空');
    if (proactive != null && !proactive.isValid) {
      throw ArgumentError('主动消息间隔无效');
    }
    if (maxHandoffRounds != null &&
        (maxHandoffRounds < 0 || maxHandoffRounds > maxRoundSetting)) {
      throw ArgumentError('互聊轮数无效');
    }
    final db = await database();
    final updated = await db.transaction((txn) async {
      final rows = await txn.query(
        groupsTable,
        where: 'id = ?',
        whereArgs: [id],
      );
      if (rows.isEmpty) throw StateError('群聊不存在');
      final group = GroupChat.fromRow(rows.single);
      final previous = group.proactive;
      final changed =
          proactive != null &&
          (previous.enabled != proactive.enabled ||
              previous.minMinutes != proactive.minMinutes ||
              previous.maxMinutes != proactive.maxMinutes);
      final updates = <String, Object?>{
        if (name != null && name.trim() != group.name) 'name': name.trim(),
        if (avatar != null && avatar != group.avatar) 'avatar': avatar,
        if (handoff != null && handoff != group.handoff)
          'handoff': handoff ? 1 : 0,
        if (maxHandoffRounds != null &&
            maxHandoffRounds != group.maxHandoffRounds)
          'max_handoff_rounds': maxHandoffRounds,
        if (changed) ...{
          'proactive_enabled': proactive.enabled ? 1 : 0,
          'proactive_min': proactive.minMinutes,
          'proactive_max': proactive.maxMinutes,
          'proactive_due_at': proactive.enabled
              ? proactive.nextDeadline(
                  DateTime.now().millisecondsSinceEpoch,
                  Random().nextInt,
                )
              : 0,
        },
      };
      if (updates.isEmpty) return false;
      await txn.update(groupsTable, updates, where: 'id = ?', whereArgs: [id]);
      return true;
    });
    if (!updated) return;
    revision.value++;
    scheduleRevision.value++;
  }

  Future<List<({GroupChat group, int deadline})>> proactiveSchedule() async =>
      (await (await database()).query(
            groupsTable,
            where:
                'is_disabled = 0 AND proactive_enabled = 1 AND proactive_due_at > 0',
            orderBy: 'proactive_due_at ASC',
          ))
          .map(
            (row) => (
              group: GroupChat.fromRow(row),
              deadline: row['proactive_due_at'] as int,
            ),
          )
          .toList();

  Future<bool> claimProactive(
    int id, {
    required int due,
    required int now,
    required int next,
  }) async =>
      (await (await database()).update(
        groupsTable,
        {'proactive_due_at': next},
        where:
            'id = ? AND is_disabled = 0 AND proactive_enabled = 1 '
            'AND proactive_due_at = ? AND proactive_due_at <= ?',
        whereArgs: [id, due, now],
      )) ==
      1;

  Future<bool> takeHandoffRound(int id) async =>
      (await (await database()).rawUpdate(
        '''
        UPDATE group_chats SET handoff_rounds_used = handoff_rounds_used + 1
        WHERE id = ? AND is_disabled = 0 AND handoff = 1
          AND handoff_rounds_used < max_handoff_rounds
      ''',
        [id],
      )) ==
      1;

  Future<void> updateMembers(int id, List<String> members) {
    if (members.isEmpty) throw ArgumentError('请至少保留一位机器人');
    return _update(id, {'members': jsonEncode(members.toSet().toList())});
  }

  Future<void> _update(int id, Map<String, Object?> values) async {
    final count = await (await database()).update(
      groupsTable,
      values,
      where: 'id = ?',
      whereArgs: [id],
    );
    if (count == 0) throw StateError('群聊不存在');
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
    cardJson: row['card_json'] as String?,
    audioRecognition: AudioRecognition.fromStorage(
      row['audio_recognition_json'],
    ),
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

  Future<List<GroupMessage>> contextHistory(
    int groupId,
    int budget, {
    bool includeAudioCues = true,
  }) async {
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
        cost += estimateTokens(
          jsonEncode(
            GroupTurn.historyEntry(message, includeAudioCues: includeAudioCues),
          ),
        );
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
    'card_json': message.cardJson,
    'audio_recognition_json': message.audioRecognition?.encode(),
  };

  Future<int> append(int groupId, GroupMessage message) async {
    final id = await (await database()).transaction((txn) async {
      final groups = await txn.query(
        groupsTable,
        columns: ['is_disabled'],
        where: 'id = ?',
        whereArgs: [groupId],
      );
      if (groups.isEmpty) throw StateError('群聊不存在');
      if (groups.single['is_disabled'] == 1) throw StateError('群聊已禁用');
      final id = await txn.insert(messagesTable, messageRow(groupId, message));
      if (message.isUser) {
        await txn.update(
          groupsTable,
          {'handoff_rounds_used': 0},
          where: 'id = ?',
          whereArgs: [groupId],
        );
      }
      return id;
    });
    revision.value++;
    _messageChanges.add(groupId);
    return id;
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
    revision.value++;
  }

  Future<void> dissolve(int groupId) async {
    await (await database()).transaction((txn) async {
      await txn.delete(
        messagesTable,
        where: 'group_id = ?',
        whereArgs: [groupId],
      );
      await txn.delete(groupsTable, where: 'id = ?', whereArgs: [groupId]);
    });
    revision.value++;
    scheduleRevision.value++;
  }
}
