import 'builtin_generation_settings.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'db.dart';
import 'ai.dart';
import 'bot_state.dart';
import 'chat_memory_store.dart';
import 'native_background_coordinator.dart';
import 'proactive_request_gate.dart';
import 'memory_prompt_policy.dart';
import 'memory_retrieval_service.dart';
import 'memory_retrieval_policy.dart';

/// 世界书条目模型
class WorldBookEntry {
  final String id;
  final String bookId;
  final String? botId;
  final String title;
  final String content;
  final String comment;
  final List<String> keys;
  final List<String> secondaryKeys;
  final String keyMode; // 'any' | 'all'
  final bool caseSensitive;
  final bool matchWholeWords;
  final bool useRegex;
  final String
  position; // 'before_char' | 'after_char' | 'depth_N' | 'author_note'
  final int insertionOrder;
  final int priority;
  final bool enabled;
  final int activationCount;
  final int? lastActivatedAt;
  final int createdAt;
  final int updatedAt;

  WorldBookEntry({
    required this.id,
    required this.bookId,
    this.botId,
    required this.title,
    required this.content,
    this.comment = '',
    required this.keys,
    this.secondaryKeys = const [],
    this.keyMode = 'any',
    this.caseSensitive = false,
    this.matchWholeWords = false,
    this.useRegex = false,
    this.position = 'after_char',
    this.insertionOrder = 100,
    this.priority = 50,
    this.enabled = true,
    this.activationCount = 0,
    this.lastActivatedAt,
    required this.createdAt,
    required this.updatedAt,
  });

  factory WorldBookEntry.fromMap(Map<String, dynamic> map) {
    return WorldBookEntry(
      id: map['id'] as String,
      bookId: map['book_id'] as String,
      botId: map['bot_id'] as String?,
      title: map['title'] as String,
      content: map['content'] as String,
      comment: map['comment'] as String? ?? '',
      keys: (jsonDecode(map['keys'] as String) as List).cast<String>(),
      secondaryKeys:
          (jsonDecode(map['secondary_keys'] as String? ?? '[]') as List)
              .cast<String>(),
      keyMode: map['key_mode'] as String? ?? 'any',
      caseSensitive: (map['case_sensitive'] as int? ?? 0) == 1,
      matchWholeWords: (map['match_whole_words'] as int? ?? 0) == 1,
      useRegex: (map['use_regex'] as int? ?? 0) == 1,
      position: map['position'] as String? ?? 'after_char',
      insertionOrder: map['insertion_order'] as int? ?? 100,
      priority: map['priority'] as int? ?? 50,
      enabled: (map['enabled'] as int? ?? 1) == 1,
      activationCount: map['activation_count'] as int? ?? 0,
      lastActivatedAt: map['last_activated_at'] as int?,
      createdAt: map['created_at'] as int,
      updatedAt: map['updated_at'] as int,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'book_id': bookId,
      'bot_id': botId,
      'title': title,
      'content': content,
      'comment': comment,
      'keys': jsonEncode(keys),
      'secondary_keys': jsonEncode(secondaryKeys),
      'key_mode': keyMode,
      'case_sensitive': caseSensitive ? 1 : 0,
      'match_whole_words': matchWholeWords ? 1 : 0,
      'use_regex': useRegex ? 1 : 0,
      'position': position,
      'insertion_order': insertionOrder,
      'priority': priority,
      'enabled': enabled ? 1 : 0,
      'activation_count': activationCount,
      'last_activated_at': lastActivatedAt,
      'created_at': createdAt,
      'updated_at': updatedAt,
    };
  }
}

/// 世界书服务
class WorldBookService {
  static WorldBookService? _instance;
  static WorldBookService get instance => _instance ??= WorldBookService._();

  WorldBookService._();

  final DBManager db = DBManager();

  bool _scanning = false;

  Future<int?> nextWake(String botId) async {
    if (!await BuiltinGenerationSettings.enabled(
      BuiltinGenerationSettings.worldBook,
    )) {
      return null;
    }
    final bot = await db.getBotById(botId);
    if (bot == null || isBotDisabled(bot['is_disabled'])) return null;
    return ChatMemoryStore.wakeAt(await db.database, botId, DateTime.now());
  }

  Future<void> onChatDelivered(String botId) async {
    try {
      final deadline = await nextWake(botId);
      await NativeBackgroundCoordinator.scheduleMemoryReview(botId, deadline);
      if (deadline != null &&
          deadline <= DateTime.now().millisecondsSinceEpoch) {
        await triggerMemoryJudgment(botId);
        await NativeBackgroundCoordinator.scheduleMemoryReview(
          botId,
          await nextWake(botId),
        );
      }
    } catch (error) {
      debugPrint('[WorldBook] Could not check delivered chat: $error');
    }
  }

  Future<void> runDue({bool refreshAlarms = false}) async {
    if (_scanning) return;
    _scanning = true;
    try {
      final database = await db.database;
      final rows = await database.query(
        'chat_memory_state',
        columns: ['bot_id'],
      );
      for (final row in rows) {
        final botId = row['bot_id'] as String;
        final due = await nextWake(botId);
        if (due != null && due <= DateTime.now().millisecondsSinceEpoch) {
          await onChatDelivered(botId);
        } else if (refreshAlarms) {
          await NativeBackgroundCoordinator.scheduleMemoryReview(botId, due);
        }
      }
    } catch (error) {
      debugPrint('[WorldBook] Could not check memory deadlines: $error');
    } finally {
      _scanning = false;
    }
  }

  Future<void> triggerMemoryJudgment(String botId) async {
    final job = 'chat_memory_$botId';
    String? lease;
    Duration? retry;
    try {
      final database = await db.database;
      final due = await nextWake(botId);
      if (due == null || due > DateTime.now().millisecondsSinceEpoch) return;
      lease = await db.claimBackgroundJob(
        job,
        lease: const Duration(minutes: 6),
      );
      if (lease == null) return;
      final snapshot = await database.transaction(
        (txn) => ChatMemoryStore.take(txn, botId, DateTime.now()),
      );
      if (snapshot == null) return;
      if (!snapshot.forced &&
          !snapshot.noon &&
          await ProactiveRequestGate.chatInProgress(database, botId)) {
        retry = const Duration(seconds: 30);
        return;
      }

      // Linked user rows belong to a delivered turn even if the UI has not yet
      // cleared an earlier failed attempt's status. Never summarize tool annotations
      // or an inner thought as something that was said to the user.
      final fresh = recentTaskMessages(
        snapshot.rows.reversed
            .map(
              (m) => {
                ...m,
                if (m['role'] == 'user') ...{
                  'send_status': 'sent',
                  'error_code': null,
                  'error_log': null,
                },
              },
            )
            .toList(),
        limit: snapshot.rows.length,
      );
      final recentWorldBook = await db.queryMemories(botId, limit: 200);
      final existing = recentWorldBook
          .where((m) => m['category'] == '记忆')
          .toList();
      final token = AICancellationToken();
      retry = const Duration(minutes: 1);
      final actions = fresh.isEmpty
          ? <Map<String, dynamic>>[]
          : await (() async {
              final result = await AIManager()
                  .sendMessage(
                    botId: botId,
                    task: AIRequestTask.memoryReview,
                    text: worldBookReviewPrompt(
                      now: DateTime.now(),
                      transcript: taskTranscript(fresh),
                      recentWorldBook: recentWorldBook,
                      existing: existing,
                    ),
                    priority: false,
                    persistResponse: false,
                    cancellationToken: token,
                  )
                  .timeout(
                    const Duration(minutes: 4),
                    onTimeout: () {
                      token.cancel();
                      throw TimeoutException('世界书总结超时');
                    },
                  );
              if (result['success'] != true) {
                throw StateError(result['error']?.toString() ?? '世界书总结失败');
              }
              return validateMemoryReview(
                jsonDecode(result['reply'] as String),
                existing,
              );
            })();
      final saved = await database.transaction((txn) async {
        final guard = await txn.query(
          'kv_store',
          where: 'key = ? AND value = ?',
          whereArgs: ['job_lease_$job', lease],
        );
        final enabled = await txn.query(
          'kv_store',
          columns: ['value'],
          where: 'key = ?',
          whereArgs: [BuiltinGenerationSettings.worldBook],
        );
        if (guard.isEmpty ||
            enabled.firstOrNull?['value'] == 'false' ||
            !await ChatMemoryStore.advance(
              txn,
              botId,
              snapshot,
              DateTime.now(),
            )) {
          return false;
        }
        final stamp = DateTime.now().microsecondsSinceEpoch;
        for (var i = 0; i < actions.length; i++) {
          final action = actions[i];
          final type = action['type'];
          final now = DateTime.now().millisecondsSinceEpoch;
          if (type == 'delete') {
            await txn.delete(
              'memories',
              where: 'bot_id = ? AND id = ? AND category = ?',
              whereArgs: [botId, action['id'], '记忆'],
            );
            continue;
          }
          final values = memoryReviewValues(action, now);
          if (type == 'create') {
            if (existing.any((m) => m['content'] == action['content']))
              continue;
            await txn.insert('memories', {
              ...values,
              'id': 'mem_${botId}_${stamp}_$i',
              'bot_id': botId,
              'category': '记忆',
              'type': 'short',
              'timestamp': now,
            });
          } else {
            await txn.update(
              'memories',
              values,
              where: 'bot_id = ? AND id = ? AND category = ?',
              whereArgs: [botId, action['id'], '记忆'],
            );
          }
        }
        return true;
      });
      retry = null;
      if (saved) {
        debugPrint('[WorldBook] 记忆总结完成，执行了 ${actions.length} 个操作');
      }
    } catch (e, st) {
      debugPrint('[WorldBook] 记忆总结失败，上下文未缩短: $e');
      debugPrint(st.toString());
    } finally {
      if (lease != null)
        await db.releaseBackgroundJob(job, lease, cooldown: retry);
    }
  }

  /// 激活世界书条目（根据对话内容匹配）
  Future<List<WorldBookEntry>> activateEntries({
    required String botId,
    required String conversationText,
    int scanDepth = 10,
  }) async {
    final database = await db.database;

    // 1. 获取该机器人的所有启用条目（包括全局条目）
    final rows = await database.query(
      'world_book_entries',
      where: '(bot_id = ? OR bot_id IS NULL) AND enabled = 1',
      whereArgs: [botId],
      orderBy: 'priority DESC, insertion_order ASC',
    );

    if (rows.isEmpty) return [];

    final entries = rows.map((r) => WorldBookEntry.fromMap(r)).toList();
    final activated = <WorldBookEntry>[];
    final now = DateTime.now().millisecondsSinceEpoch;

    // 2. 对每个条目进行匹配测试
    for (final entry in entries) {
      if (_matchEntry(entry, conversationText)) {
        activated.add(entry);

        // 3. 更新激活统计
        await database.update(
          'world_book_entries',
          {
            'activation_count': entry.activationCount + 1,
            'last_activated_at': now,
          },
          where: 'id = ?',
          whereArgs: [entry.id],
        );
      }
    }

    return activated;
  }

  /// 匹配单个条目
  static bool _matchEntry(WorldBookEntry entry, String text) {
    // 主键匹配
    final primaryMatched = _matchKeys(
      entry.keys,
      text,
      entry.caseSensitive,
      entry.matchWholeWords,
      entry.useRegex,
      entry.keyMode,
    );

    if (!primaryMatched) return false;

    // 次要键匹配（如果存在）
    if (entry.secondaryKeys.isNotEmpty) {
      return _matchKeys(
        entry.secondaryKeys,
        text,
        entry.caseSensitive,
        entry.matchWholeWords,
        entry.useRegex,
        'any', // 次要键总是any模式
      );
    }

    return true;
  }

  /// 匹配关键词列表
  static bool _matchKeys(
    List<String> keys,
    String text,
    bool caseSensitive,
    bool matchWholeWords,
    bool useRegex,
    String mode,
  ) {
    if (keys.isEmpty) return false;

    final testText = caseSensitive ? text : text.toLowerCase();

    int matchedCount = 0;
    for (final key in keys) {
      final testKey = caseSensitive ? key : key.toLowerCase();

      bool matched = false;
      if (useRegex) {
        try {
          final regex = RegExp(testKey, caseSensitive: caseSensitive);
          matched = regex.hasMatch(text);
        } catch (_) {
          matched = testText.contains(testKey);
        }
      } else if (matchWholeWords) {
        final pattern = RegExp(
          r'\b' + RegExp.escape(testKey) + r'\b',
          caseSensitive: caseSensitive,
        );
        matched = pattern.hasMatch(text);
      } else {
        matched = testText.contains(testKey);
      }

      if (matched) {
        matchedCount++;
        if (mode == 'any') return true; // any模式：任意匹配即返回
      }
    }

    return mode == 'all' && matchedCount == keys.length; // all模式：全部匹配
  }

  /// 格式化激活的条目为提示词注入文本
  static String formatActivatedEntries(List<WorldBookEntry> entries) {
    if (entries.isEmpty) return '';

    final grouped = <String, List<WorldBookEntry>>{};
    for (final entry in entries) {
      grouped.putIfAbsent(entry.position, () => []).add(entry);
    }

    // 按position分组排序并拼接
    final buffer = StringBuffer();
    for (final position in ['before_char', 'after_char', 'author_note']) {
      final list = grouped[position];
      if (list != null && list.isNotEmpty) {
        // 按insertion_order排序
        list.sort((a, b) => a.insertionOrder.compareTo(b.insertionOrder));
        for (final entry in list) {
          buffer.writeln(
            '[记录时间：${DateTime.fromMillisecondsSinceEpoch(entry.createdAt).toIso8601String()}] ${entry.content.trim()}',
          );
          buffer.writeln();
        }
      }
    }

    return buffer.toString().trim();
  }

  /// 创建条目
  Future<String> createEntry({
    required String bookId,
    String? botId,
    required String title,
    required String content,
    String comment = '',
    required List<String> keys,
    List<String> secondaryKeys = const [],
    String keyMode = 'any',
    bool caseSensitive = false,
    bool matchWholeWords = false,
    bool useRegex = false,
    String position = 'after_char',
    int insertionOrder = 100,
    int priority = 50,
  }) async {
    final database = await db.database;
    final now = DateTime.now().millisecondsSinceEpoch;
    final id = 'wb_${now}_${content.hashCode.abs()}';

    final entry = WorldBookEntry(
      id: id,
      bookId: bookId,
      botId: botId,
      title: title,
      content: content,
      comment: comment,
      keys: keys,
      secondaryKeys: secondaryKeys,
      keyMode: keyMode,
      caseSensitive: caseSensitive,
      matchWholeWords: matchWholeWords,
      useRegex: useRegex,
      position: position,
      insertionOrder: insertionOrder,
      priority: priority,
      createdAt: now,
      updatedAt: now,
    );

    await database.insert('world_book_entries', entry.toMap());
    return id;
  }

  /// 更新条目
  Future<void> updateEntry(String entryId, Map<String, dynamic> updates) async {
    final database = await db.database;
    final now = DateTime.now().millisecondsSinceEpoch;

    final data = Map<String, dynamic>.from(updates);
    data['updated_at'] = now;

    // 处理List类型字段
    if (data.containsKey('keys') && data['keys'] is List) {
      data['keys'] = jsonEncode(data['keys']);
    }
    if (data.containsKey('secondaryKeys') && data['secondaryKeys'] is List) {
      data['secondary_keys'] = jsonEncode(data['secondaryKeys']);
      data.remove('secondaryKeys');
    }

    // 处理bool类型字段
    for (final field in [
      'caseSensitive',
      'matchWholeWords',
      'useRegex',
      'enabled',
    ]) {
      if (data.containsKey(field) && data[field] is bool) {
        final snakeCase = field.replaceAllMapped(
          RegExp(r'[A-Z]'),
          (m) => '_${m.group(0)!.toLowerCase()}',
        );
        data[snakeCase] = data[field] ? 1 : 0;
        data.remove(field);
      }
    }

    await database.update(
      'world_book_entries',
      data,
      where: 'id = ?',
      whereArgs: [entryId],
    );
  }

  /// 删除条目
  Future<void> deleteEntry(String entryId) async {
    final database = await db.database;
    await database.delete(
      'world_book_entries',
      where: 'id = ?',
      whereArgs: [entryId],
    );
  }

  /// 获取条目列表
  Future<List<WorldBookEntry>> getEntries({
    String? bookId,
    String? botId,
  }) async {
    final database = await db.database;

    String? where;
    List<dynamic>? whereArgs;

    if (bookId != null && botId != null) {
      where = 'book_id = ? AND (bot_id = ? OR bot_id IS NULL)';
      whereArgs = [bookId, botId];
    } else if (bookId != null) {
      where = 'book_id = ?';
      whereArgs = [bookId];
    } else if (botId != null) {
      where = 'bot_id = ? OR bot_id IS NULL';
      whereArgs = [botId];
    }

    final rows = await database.query(
      'world_book_entries',
      where: where,
      whereArgs: whereArgs,
      orderBy: 'priority DESC, insertion_order ASC',
    );

    return rows.map((r) => WorldBookEntry.fromMap(r)).toList();
  }

  /// 创建世界书
  Future<String> createBook({
    required String name,
    String description = '',
    String? botId,
    bool isGlobal = false,
  }) async {
    final database = await db.database;
    final now = DateTime.now().millisecondsSinceEpoch;
    final id = 'book_${now}_${name.hashCode.abs()}';

    await database.insert('world_books', {
      'id': id,
      'name': name,
      'description': description,
      'bot_id': botId,
      'is_global': isGlobal ? 1 : 0,
      'created_at': now,
      'updated_at': now,
    });

    return id;
  }

  /// 获取世界书列表
  Future<List<Map<String, dynamic>>> getBooks({String? botId}) async {
    final database = await db.database;

    String? where;
    List<dynamic>? whereArgs;

    if (botId != null) {
      where = 'bot_id = ? OR is_global = 1';
      whereArgs = [botId];
    }

    return await database.query(
      'world_books',
      where: where,
      whereArgs: whereArgs,
      orderBy: 'updated_at DESC',
    );
  }

  /// 删除世界书（级联删除所有条目）
  Future<void> deleteBook(String bookId) async {
    final database = await db.database;
    await database.delete('world_books', where: 'id = ?', whereArgs: [bookId]);
  }

  // ========== N-gram 语义匹配（零成本方案）==========

  /// 生成 n-gram 集合
  static Set<String> _ngrams(String text, int n) {
    final grams = <String>{};
    final cleaned = text.replaceAll(RegExp(r'\s+'), '');
    for (int i = 0; i <= cleaned.length - n; i++) {
      grams.add(cleaned.substring(i, i + n));
    }
    return grams;
  }

  /// 计算 Jaccard 相似度
  static double _jaccardSimilarity(String a, String b, int n) {
    final gramsA = _ngrams(a, n);
    final gramsB = _ngrams(b, n);
    if (gramsA.isEmpty && gramsB.isEmpty) return 1.0;
    if (gramsA.isEmpty || gramsB.isEmpty) return 0.0;
    final intersection = gramsA.intersection(gramsB).length;
    final union = gramsA.union(gramsB).length;
    return union > 0 ? intersection / union : 0.0;
  }

  /// 混合相似度（2-gram + 3-gram）
  static double hybridSimilarity(String a, String b) {
    return _jaccardSimilarity(a, b, 2) * 0.6 +
        _jaccardSimilarity(a, b, 3) * 0.4;
  }

  /// N-gram 语义激活（用于关键词匹配失败时的补充）
  Future<List<WorldBookEntry>> activateEntriesNGram({
    required String botId,
    required String query,
    double threshold = 0.2,
    int limit = 5,
  }) async {
    final database = await db.database;

    // 获取所有启用条目
    final rows = await database.query(
      'world_book_entries',
      where: '(bot_id = ? OR bot_id IS NULL) AND enabled = 1',
      whereArgs: [botId],
    );

    if (rows.isEmpty) return [];

    final entries = rows.map((r) => WorldBookEntry.fromMap(r)).toList();
    final scored = <Map<String, dynamic>>[];

    for (final entry in entries) {
      // 计算标题和内容的综合相似度
      final titleSim = hybridSimilarity(query, entry.title);
      final contentSim = hybridSimilarity(query, entry.content);
      final score = max(titleSim * 1.2, contentSim); // 标题权重更高

      if (score > threshold) {
        scored.add({'entry': entry, 'score': score});
      }
    }

    // 按相似度排序
    scored.sort(
      (a, b) => (b['score'] as double).compareTo(a['score'] as double),
    );

    // 更新激活统计
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final item in scored.take(limit)) {
      final entry = item['entry'] as WorldBookEntry;
      await database.update(
        'world_book_entries',
        {
          'activation_count': entry.activationCount + 1,
          'last_activated_at': now,
        },
        where: 'id = ?',
        whereArgs: [entry.id],
      );
    }

    return scored.take(limit).map((s) => s['entry'] as WorldBookEntry).toList();
  }

  // ========== 记忆评分系统 ==========

  /// 计算记忆激活评分（综合时间衰减、激活强度、情绪匹配）
  static double calculateActivationScore({
    required WorldBookEntry entry,
    required String query,
    double currentEmotionValence = 0.0, // -1到+1，当前用户/机器人情绪
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;

    // 1. 时间新近度得分（Recency）
    final daysSinceActivation = entry.lastActivatedAt != null
        ? (now - entry.lastActivatedAt!) / 86400000
        : 9999.0;
    final recencyScore = 1.0 / (1.0 + daysSinceActivation * 0.05); // 20天后衰减到0.5

    // 2. 历史激活强度（Signal）
    final signalScore = min(entry.activationCount * 0.1, 1.0);

    // 3. 关键词匹配强度（Cue）
    final keyMatchCount = entry.keys
        .where((key) => query.toLowerCase().contains(key.toLowerCase()))
        .length;
    final cueScore = min(keyMatchCount / max(entry.keys.length, 1), 1.0);

    // 4. 优先级权重
    final priorityWeight = entry.priority / 100.0;

    // 综合评分（可根据实际情况调整权重）
    final rawScore =
        signalScore * 0.2 +
        cueScore * 2.0 +
        recencyScore * 1.0 +
        priorityWeight * 0.5;

    // Sigmoid 归一化到 0-1
    return 1.0 / (1.0 + exp(-rawScore));
  }

  /// Compatibility entry point: all callers share the live memory hybrid search.
  Future<List<WorldBookEntry>> activateEntriesIntelligent({
    required String botId,
    required String conversationText,
    int maxResults = 5,
    double ngramThreshold = 0.2, // Retained for source compatibility only.
  }) async {
    final rows = await MemoryRetrievalService.instance.search(
      botId,
      conversationText,
      limit: maxResults,
    );
    return rows
        .map(
          (r) => WorldBookEntry(
            id: r['id'].toString(),
            bookId: r['book_id']?.toString() ?? 'memories',
            botId: r['bot_id']?.toString(),
            title: r['title']?.toString() ?? '',
            content: r['content']?.toString() ?? '',
            keys: memoryKeys(
              r['_source'] == 'world_book_entries' ? r['keys'] : r['keys_json'],
            ),
            priority: memoryImportance(r) * 20,
            createdAt: (r['timestamp'] as num?)?.toInt() ?? 0,
            updatedAt: (r['updated_at'] as num?)?.toInt() ?? 0,
          ),
        )
        .toList();
  }

  // ========== 工具调用：记忆库搜索 ==========

  /// 供机器人主动搜索记忆库（tool 调用）
  Future<Map<String, dynamic>> searchMemoryForTool({
    required String botId,
    required String query,
    int limit = 5,
  }) async {
    try {
      debugPrint('[WorldBook] 机器人主动搜索记忆：$query');

      final results = await MemoryRetrievalService.instance.search(
        botId,
        query,
        limit: limit,
      );
      return {
        'success': true,
        'found': results.isNotEmpty,
        'count': results.length,
        'results': results
            .map(
              (r) => {
                'id': r['id'],
                'source': r['_source'],
                'category': r['category'],
                'title': r['title'],
                'content': r['content'],
                'importance': r['importance'],
                'type': r['type'],
                'timestamp': r['timestamp'],
              },
            )
            .toList(),
      };
    } catch (e) {
      debugPrint('[WorldBook] 搜索记忆异常: $e');
      return {'success': false, 'error': e.toString()};
    }
  }
}
