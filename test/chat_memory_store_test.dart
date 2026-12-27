import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:skytide/chat_memory_policy.dart';
import 'package:skytide/chat_memory_store.dart';
import 'package:skytide/db.dart';
import 'package:sqflite/sqflite.dart';

import 'support/sqlite_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final db = DBManager();
  const bot = 'memory-bot';
  final start = DateTime(2026, 12, 1, 9);
  DateTime at(int seconds) => start.add(Duration(seconds: seconds));
  late SqliteBridge bridge;
  late Database database;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    bridge = SqliteBridge();
    await bridge.open();
    database = await db.database;
    await db.insertBot({'id': bot, 'name': '机器人'});
    await ChatMemoryStore.prepare(database, bot);
  });

  tearDown(() => bridge.close());

  Map<String, dynamic> row(String id, String role, int stamp) => {
    'id': id,
    'bot_id': bot,
    'role': role,
    'type': 'text',
    'content': id,
    'timestamp': at(stamp).millisecondsSinceEpoch,
  };

  Future<void> turn(
    int i, {
    bool farewell = false,
    bool proactive = false,
  }) async {
    final input = [row('user-$i', 'user', i), row('extra-$i', 'user', i)];
    final replies = [
      row('reply-$i', 'assistant', i),
      row('part-$i', 'assistant', i),
    ];
    await database.transaction((txn) async {
      for (final message in [...(proactive ? [] : input), ...replies]) {
        await txn.insert('chat_history', message);
      }
      await ChatMemoryStore.record(
        txn,
        botId: bot,
        requestId: 'request-$i',
        inputIds: proactive ? {} : input.map((m) => m['id'] as String).toSet(),
        replies: replies,
        farewell: farewell,
        requestStartedAt: at(i).millisecondsSinceEpoch,
        now: at(i).millisecondsSinceEpoch,
      );
    });
  }

  Future<ChatMemorySnapshot?> snapshot(DateTime now) =>
      database.transaction((txn) => ChatMemoryStore.take(txn, bot, now));

  Future<int> turns() async => Sqflite.firstIntValue(
    await database.rawQuery('SELECT COUNT(*) FROM chat_memory_turns'),
  )!;

  test(
    'default thresholds ignore bubble count; farewell and 5-minute idle require 35 rounds',
    () async {
      for (var i = 1; i <= 34; i++) {
        await turn(i, farewell: i == 34, proactive: i == 5);
      }
      expect(await turns(), 34);
      expect(await snapshot(at(500)), isNull);
      await turn(35);
      expect(await snapshot(at(334)), isNull);
      final selected = (await snapshot(at(335)))!;
      expect(selected.newFloor, 20);
      expect(selected.rows.map((m) => m['id']), contains('reply-5'));
      expect(selected.rows.map((m) => m['id']), isNot(contains('user-5')));
      expect(selected.rows.map((m) => m['id']), contains('part-20'));
      expect(selected.rows.map((m) => m['id']), isNot(contains('reply-21')));
      await turn(36, farewell: true);
      expect((await snapshot(at(36)))!.forced, isFalse);
    },
  );

  test(
    'force at 50, preserve messages and concurrent rounds, then roll again',
    () async {
      for (var i = 1; i <= 49; i++) {
        await turn(i);
      }
      expect(await snapshot(at(49)), isNull);
      await turn(50);
      final first = (await snapshot(at(50)))!;
      expect(first.forced, isTrue);
      expect(first.newFloor, 35);
      expect(first.rows, hasLength(140));

      // Abandoning a failed summary must not advance its cursor.
      expect((await snapshot(at(51)))!.newFloor, first.newFloor);
      await turn(51);
      expect(
        await ChatMemoryStore.advance(database, bot, first, at(52)),
        isTrue,
      );
      expect(
        await ChatMemoryStore.advance(database, bot, first, at(52)),
        isFalse,
      );
      final visible = await ChatMemoryStore.history(database, bot, {});
      expect(
        visible.where((m) => (m['id'] as String).startsWith('reply-')),
        hasLength(16),
      );
      expect(visible.map((m) => m['id']), containsAll(['user-36', 'reply-51']));
      expect(visible.map((m) => m['id']), isNot(contains('reply-35')));
      expect(await db.queryMessages(bot), hasLength(204));

      for (var i = 52; i <= 69; i++) {
        await turn(i);
      }
      expect(await snapshot(at(600)), isNull);
      await turn(70, farewell: true);
      final second = (await snapshot(at(70)))!;
      expect(second.floor, 35);
      expect(second.newFloor, 55);
      expect(
        second.rows.map((m) => m['id']),
        containsAll(['user-36', 'reply-55']),
      );
      expect(second.rows.map((m) => m['id']), isNot(contains('reply-56')));
    },
  );

  test(
    'all-message scope keeps same raw window; noon works during live chat only above threshold',
    () async {
      await db.setKV(
        ChatMemorySettings.key,
        const ChatMemorySettings(
          keep: 2,
          trigger: 3,
          force: 5,
          scope: ChatMemoryScope.all,
        ).encode(),
      );
      await turn(1);
      await turn(2);
      final noon = DateTime(start.year, start.month, start.day, 12);
      expect(await snapshot(noon), isNull);
      await turn(3);
      await ChatMemoryStore.noteUserActivity(
        database,
        bot,
        noon.millisecondsSinceEpoch - 1000,
      );
      expect(await snapshot(noon.subtract(const Duration(seconds: 1))), isNull);
      final daily = (await snapshot(noon))!;
      expect(daily.noon, isTrue);
      expect(daily.newFloor, 1);
      expect(daily.rows, hasLength(12));
      expect(await ChatMemoryStore.advance(database, bot, daily, noon), isTrue);
      final ids = (await ChatMemoryStore.history(database, bot, {
        'user-1',
      })).map((m) => m['id']);
      expect(ids, containsAll(['user-1', 'reply-2', 'reply-3']));
      expect(ids, isNot(contains('reply-1')));
    },
  );

  test(
    'clear invalidates in-flight summaries and duplicate/native writes count once',
    () async {
      await db.setKV(
        ChatMemorySettings.key,
        const ChatMemorySettings(keep: 1, trigger: 2, force: 3).encode(),
      );
      await turn(1);
      await turn(2, farewell: true);
      final old = (await snapshot(at(2)))!;
      await ChatMemoryStore.record(
        database,
        botId: bot,
        requestId: 'request-2',
        inputIds: {},
        replies: [row('reply-2', 'assistant', 2)],
        now: at(2).millisecondsSinceEpoch,
        requestStartedAt: at(2).millisecondsSinceEpoch,
        farewell: true,
      );
      expect(await turns(), 2);
      await db.clearChatHistory(bot);
      final epoch = await ChatMemoryStore.prepare(database, bot);
      expect(epoch, isNot(old.epoch));
      expect(await ChatMemoryStore.advance(database, bot, old, at(3)), isFalse);
      expect(await turns(), 0);
      expect(await ChatMemoryStore.history(database, bot, {}), isEmpty);
    },
  );

  test(
    'failed delivery transaction leaves neither replies nor counted rounds',
    () async {
      await expectLater(
        db.insertChatReply(
          [row('not-delivered', 'assistant', 1)],
          record: (txn, _) async => throw StateError('delivery did not commit'),
        ),
        throwsStateError,
      );
      expect(await turns(), 0);
      expect(await db.queryMessages(bot), isEmpty);
    },
  );

  test(
    'pre-upgrade segmented replies group together and old failed turns are ignored',
    () {
      Map<String, Object?> legacy(
        String id,
        String role, {
        String? group,
        String? error,
      }) => {
        'id': id,
        'role': role,
        'reply_group_id': group,
        'error_code': error,
      };
      final turns = ChatMemoryStore.legacyTurns([
        legacy('input1', 'user'),
        legacy('failed', 'assistant', error: 'network'),
        legacy('thought', 'assistant', group: 't'),
        legacy('first', 'assistant', group: 't'),
        legacy('input2', 'user'),
        legacy('last', 'assistant', group: 't'),
        legacy('reply2', 'assistant'),
      ]);
      expect(turns.map((turn) => turn.map((row) => row['id'])), [
        ['input1', 'thought', 'first', 'last'],
        ['input2', 'reply2'],
      ]);
    },
  );

  test(
    'invalid preferences fall back as a unit and English bye uses a word boundary',
    () {
      expect(
        ChatMemorySettings.decode('{"keep":35,"trigger":15,"force":50}').keep,
        15,
      );
      expect(ChatMemorySettings.decode(null).scope, ChatMemoryScope.older);
      expect(chatMemoryFarewell('晚安！'), isTrue);
      expect(chatMemoryFarewell('Goodbye!'), isTrue);
      expect(chatMemoryFarewell('Maybe a byelection'), isFalse);
    },
  );
}
