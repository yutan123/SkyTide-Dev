import 'dart:math';

import 'package:sqflite/sqflite.dart';

import 'chat_memory_policy.dart';

class ChatMemorySnapshot {
  const ChatMemorySnapshot({
    required this.epoch,
    required this.floor,
    required this.newFloor,
    required this.activity,
    required this.forced,
    required this.noon,
    required this.rows,
  });

  final String epoch;
  final int floor, newFloor, activity;
  final bool forced, noon;
  final List<Map<String, dynamic>> rows;
}

/// The ledger counts delivered requests, not chat bubbles or upstream calls.
/// The Kotlin worker writes to the same ledger in its delivery transaction.
abstract final class ChatMemoryStore {
  static Future<void> ensureSchema(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS chat_memory_state (
        bot_id TEXT PRIMARY KEY, epoch TEXT NOT NULL, floor INTEGER NOT NULL DEFAULT 0,
        last_activity INTEGER NOT NULL DEFAULT 0, last_user_activity INTEGER NOT NULL DEFAULT 0,
        initial_at INTEGER NOT NULL DEFAULT 0, farewell INTEGER NOT NULL DEFAULT 0,
        last_daily INTEGER NOT NULL DEFAULT 0
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS chat_memory_turns (
        seq INTEGER PRIMARY KEY AUTOINCREMENT, bot_id TEXT NOT NULL,
        request_id TEXT NOT NULL UNIQUE, first_at INTEGER NOT NULL, completed_at INTEGER NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_chat_memory_turn_window ON chat_memory_turns(bot_id, seq)',
    );
    await db.execute('''
      CREATE TABLE IF NOT EXISTS chat_memory_messages (
        message_id TEXT PRIMARY KEY, bot_id TEXT NOT NULL, seq INTEGER NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_chat_memory_messages_window ON chat_memory_messages(bot_id, seq)',
    );
  }

  static Future<ChatMemorySettings> settings(DatabaseExecutor db) async {
    final rows = await db.query(
      'kv_store',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: [ChatMemorySettings.key],
    );
    return ChatMemorySettings.decode(rows.firstOrNull?['value']?.toString());
  }

  static Future<Map<String, Object?>?> state(
    DatabaseExecutor db,
    String botId,
  ) async => (await db.query(
    'chat_memory_state',
    where: 'bot_id = ?',
    whereArgs: [botId],
  )).firstOrNull;

  static Future<void> noteUserActivity(
    DatabaseExecutor db,
    String botId,
    int now,
  ) async {
    await db.rawUpdate(
      '''UPDATE chat_memory_state SET last_activity = MAX(last_activity, ?),
          last_user_activity = MAX(last_user_activity, ?), farewell = 0 WHERE bot_id = ?''',
      [now, now, botId],
    );
  }

  static Future<String> prepare(Database db, String botId) async {
    final existing = await state(db, botId);
    if (existing != null) return existing['epoch'] as String;
    return db.transaction((txn) async {
      final existing = await state(txn, botId);
      if (existing != null) return existing['epoch'] as String;
      final epoch =
          (await txn.rawQuery(
                'SELECT lower(hex(randomblob(16))) AS epoch',
              )).single['epoch']
              as String;
      final legacy = await txn.rawQuery(
        '''
        SELECT id, timestamp, role, type, reply_group_id, error_code, error_log
        FROM chat_history WHERE bot_id = ? AND role IN ('user','assistant')
        ORDER BY timestamp, id
      ''',
        [botId],
      );
      // Existing records do not have request IDs for the input batch. Pair
      // pending inputs with the next delivered reply group as a one-time upgrade.
      final groups = legacyTurns(legacy);
      final config = await settings(txn);
      // Do not send years of untracked pre-upgrade history on the first request.
      // Keep a full initial window; earlier messages remain in the visible chat.
      final cursor = (await txn.query(
        'kv_store',
        columns: ['value'],
        where: 'key = ?',
        whereArgs: ['memory_review_cursor_$botId'],
      )).firstOrNull?['value'];
      final alreadyReviewed = cursor == null
          ? 0
          : groups.indexWhere(
                  (group) => group.any((row) => row['id'] == cursor),
                ) +
                1;
      final discarded = max(
        0,
        max(groups.length - config.force, alreadyReviewed - config.keep),
      );
      final retained = groups.skip(discarded);
      final initialAt = discarded == 0
          ? 0
          : retained.first.first['timestamp'] as int? ?? 0;
      await txn.insert('chat_memory_state', {
        'bot_id': botId,
        'epoch': epoch,
        'initial_at': initialAt,
        'last_activity': legacy.lastOrNull?['timestamp'] ?? 0,
      });
      final batch = txn.batch();
      for (final group in retained) {
        final first = group.first['timestamp'] as int? ?? 0;
        final last = group.last['timestamp'] as int? ?? first;
        final id = 'legacy:$epoch:${group.last['id']}';
        batch.insert('chat_memory_turns', {
          'bot_id': botId,
          'request_id': id,
          'first_at': first,
          'completed_at': last,
        });
        for (final message in group) {
          batch.rawInsert(
            '''
            INSERT OR IGNORE INTO chat_memory_messages (message_id, bot_id, seq)
            SELECT ?, ?, seq FROM chat_memory_turns WHERE request_id = ?
          ''',
            [message['id'], botId, id],
          );
        }
      }
      await batch.commit(noResult: true);
      return epoch;
    });
  }

  static List<List<Map<String, Object?>>> legacyTurns(
    List<Map<String, Object?>> chronological,
  ) {
    final groups = <List<Map<String, Object?>>>[];
    final byReply = <String, List<Map<String, Object?>>>{};
    var pending = <Map<String, Object?>>[];
    for (final row in chronological) {
      final id = row['id'] as String;
      if (row['type'] == 'call_summary' ||
          const ['sending', 'failed'].contains(row['send_status']) ||
          (row['error_log']?.toString().isNotEmpty ?? false) ||
          (row['error_code']?.toString().isNotEmpty ?? false)) {
        continue;
      }
      if (row['role'] == 'user') {
        pending.add(row);
        continue;
      }
      if (id.startsWith('plugin_')) continue;
      final group = row['reply_group_id']?.toString();
      final existing = group == null || group.isEmpty ? null : byReply[group];
      if (existing != null) {
        existing.add(row);
        continue;
      }
      final turn = [...pending, row];
      pending = [];
      groups.add(turn);
      if (group != null && group.isNotEmpty) byReply[group] = turn;
    }
    return groups;
  }

  static Future<void> clear(DatabaseExecutor db, String botId) async {
    for (final table in [
      'chat_memory_messages',
      'chat_memory_turns',
      'chat_memory_state',
    ]) {
      await db.delete(table, where: 'bot_id = ?', whereArgs: [botId]);
    }
    await db.delete(
      'kv_store',
      where: 'key IN (?, ?)',
      whereArgs: [
        'memory_review_cursor_$botId',
        'job_lease_chat_memory_$botId',
      ],
    );
  }

  static Future<void> record(
    DatabaseExecutor db, {
    required String botId,
    required String requestId,
    required Set<String> inputIds,
    required List<Map<String, dynamic>> replies,
    required bool farewell,
    required int requestStartedAt,
    required int now,
  }) async {
    if (replies.isEmpty) return;
    final turn = await db.insert('chat_memory_turns', {
      'bot_id': botId,
      'request_id': requestId,
      'first_at': replies.first['timestamp'],
      'completed_at': now,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    if (turn <= 0) return;
    // Explicit linkage prevents the next queued input, a tool receipt, or a
    // delayed segment from being assigned to the wrong request by timestamp.
    for (final id in inputIds) {
      await db.rawInsert(
        '''
        INSERT OR IGNORE INTO chat_memory_messages (message_id, bot_id, seq)
        SELECT id, bot_id, ? FROM chat_history WHERE bot_id = ? AND id = ? AND role = 'user'
      ''',
        [turn, botId, id],
      );
    }
    for (final row in replies) {
      await db.insert('chat_memory_messages', {
        'message_id': row['id'],
        'bot_id': botId,
        'seq': turn,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
    await db.rawUpdate(
      '''
      UPDATE chat_memory_turns SET first_at = COALESCE((
        SELECT MIN(h.timestamp) FROM chat_memory_messages m
        JOIN chat_history h ON h.id = m.message_id
        WHERE m.bot_id = ? AND m.seq = ?
      ), first_at) WHERE seq = ?
    ''',
      [botId, turn, turn],
    );
    await db.rawUpdate(
      '''
      UPDATE chat_memory_state SET
        farewell = CASE WHEN last_user_activity <= ? THEN ? ELSE 0 END,
        last_activity = MAX(last_activity, ?) WHERE bot_id = ?
    ''',
      [requestStartedAt, farewell ? 1 : 0, now, botId],
    );
  }

  static Future<List<Map<String, dynamic>>> history(
    Database db,
    String botId,
    Set<String> inputIds,
  ) async {
    return db.rawQuery(
      '''
      SELECT h.* FROM chat_history h
      LEFT JOIN chat_memory_messages m ON m.message_id = h.id AND m.bot_id = h.bot_id
      JOIN chat_memory_state s ON s.bot_id = h.bot_id
      WHERE h.bot_id = ? AND (h.type IS NULL OR h.type != 'call_summary') AND (
        m.seq > s.floor OR (
          m.seq IS NULL AND h.timestamp >= CASE WHEN s.floor = 0 THEN s.initial_at ELSE COALESCE((
            SELECT MIN(first_at) FROM chat_memory_turns t WHERE t.bot_id = s.bot_id AND t.seq > s.floor
          ), s.initial_at) END
        )
        ${inputIds.isEmpty ? '' : 'OR h.id IN (${List.filled(inputIds.length, '?').join(',')})'}
      ) ORDER BY h.timestamp, h.id
    ''',
      [botId, ...inputIds],
    );
  }

  static Future<int?> wakeAt(
    DatabaseExecutor db,
    String botId,
    DateTime now,
  ) async {
    final current = await state(db, botId);
    if (current == null) return null;
    final config = await settings(db);
    final floor = current['floor'] as int;
    final turns = await db.query(
      'chat_memory_turns',
      columns: ['completed_at'],
      where: 'bot_id = ? AND seq > ?',
      whereArgs: [botId, floor],
      orderBy: 'seq',
      limit: config.force,
    );
    if (turns.length < config.trigger) return null;
    final stamp = now.millisecondsSinceEpoch;
    final due = turns.length >= config.force || current['farewell'] == 1
        ? 1
        : min(
            (current['last_activity'] as int) +
                ChatMemorySettings.idleTime.inMilliseconds,
            nextChatMemoryNoon(
              now,
              turns[config.trigger - 1]['completed_at'] as int,
              current['last_daily'] as int,
            ).millisecondsSinceEpoch,
          );
    final lease = (await db.query(
      'kv_store',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: ['job_lease_chat_memory_$botId'],
    )).firstOrNull;
    final until =
        int.tryParse((lease?['value']?.toString() ?? '').split(':').first) ?? 0;
    return max(due, until > stamp ? until : 0);
  }

  static Future<ChatMemorySnapshot?> take(
    DatabaseExecutor db,
    String botId,
    DateTime now,
  ) async {
    final current = await state(db, botId);
    if (current == null) return null;
    final config = await settings(db);
    final floor = current['floor'] as int;
    final turns = await db.query(
      'chat_memory_turns',
      columns: ['seq', 'completed_at'],
      where: 'bot_id = ? AND seq > ?',
      whereArgs: [botId, floor],
      orderBy: 'seq',
    );
    if (turns.length < config.trigger) return null;
    final stamp = now.millisecondsSinceEpoch;
    final activity = current['last_activity'] as int;
    final forced = turns.length >= config.force;
    final noon = !nextChatMemoryNoon(
      now,
      turns[config.trigger - 1]['completed_at'] as int,
      current['last_daily'] as int,
    ).isAfter(now);
    if (!forced &&
        !noon &&
        current['farewell'] != 1 &&
        stamp - activity < ChatMemorySettings.idleTime.inMilliseconds)
      return null;
    final newFloor = turns[turns.length - config.keep - 1]['seq'] as int;
    final through = turns.last['seq'] as int;
    final rows = await db.rawQuery(
      '''
      SELECT h.* FROM chat_memory_messages m JOIN chat_history h ON h.id = m.message_id
      WHERE m.bot_id = ? AND m.seq > ? AND m.seq <= ? AND h.bot_id = m.bot_id
      ORDER BY m.seq, CASE h.role WHEN 'user' THEN 0 ELSE 1 END, h.timestamp, h.id
    ''',
      [botId, floor, config.scope == ChatMemoryScope.all ? through : newFloor],
    );
    return ChatMemorySnapshot(
      epoch: current['epoch'] as String,
      floor: floor,
      newFloor: newFloor,
      activity: activity,
      forced: forced,
      noon: noon,
      rows: rows,
    );
  }

  /// A deleted/reset conversation or a reclaimed worker must not write back
  /// memory. A successful snapshot leaves any concurrently delivered rounds alone.
  static Future<bool> advance(
    DatabaseExecutor db,
    String botId,
    ChatMemorySnapshot snapshot,
    DateTime now,
  ) async {
    final current = await state(db, botId);
    if (current == null ||
        current['epoch'] != snapshot.epoch ||
        current['floor'] != snapshot.floor)
      return false;
    await db.update(
      'chat_memory_state',
      {
        'floor': snapshot.newFloor,
        if (current['last_activity'] == snapshot.activity) 'farewell': 0,
        if (snapshot.noon) 'last_daily': now.millisecondsSinceEpoch,
      },
      where: 'bot_id = ?',
      whereArgs: [botId],
    );
    return true;
  }
}
