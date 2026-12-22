import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:skytide/db.dart';
import 'package:skytide/group_chat.dart';
import 'package:skytide/group_chat_store.dart';
import 'package:skytide/group_proactive_service.dart';

import 'support/sqlite_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = GroupChatStore.instance;
  const member = GroupMember('a', '小天', '');

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final bridge = SqliteBridge();
    await bridge.open();
    addTearDown(bridge.close);
  });

  test('manual activity preempts an in-flight proactive turn', () async {
    final group = await store.create([member]);
    await store.updateProfile(
      group.id,
      name: group.name,
      avatar: '',
      handoff: true,
      proactive: const GroupProactivePolicy(enabled: true),
    );
    final due = (await store.proactiveSchedule()).single.deadline;
    final started = Completer<void>();
    var finished = false;
    final scheduler = GroupProactiveService(
      store,
      clock: () => DateTime.fromMillisecondsSinceEpoch(due),
      run: (_, token) async {
        final cancelled = Completer<void>();
        token.addOnCancel(cancelled.complete);
        started.complete();
        await cancelled.future;
        finished = true;
      },
    );
    addTearDown(scheduler.stop);
    scheduler.start();
    await started.future.timeout(const Duration(seconds: 3));
    expect(scheduler.tokenFor(group.id), isNotNull);
    await scheduler.beginManual(group.id).timeout(const Duration(seconds: 3));
    expect(finished, isTrue);
    expect(scheduler.tokenFor(group.id), isNull);
    scheduler.endManual(group.id);
  });

  test(
    'group proactive deadlines are independent, atomically claimed, and not replayed',
    () async {
      final group = await store.create([member]);
      final quiet = await store.create([member]);
      await DBManager().setKV('proactive_reply', 'false');
      expect(await store.proactiveSchedule(), isEmpty);
      const policy = GroupProactivePolicy(
        enabled: true,
        minMinutes: 60,
        maxMinutes: 90,
      );
      expect(policy.nextDeadline(0, (_) => 0), 3600000);
      expect(policy.nextDeadline(0, (size) => size - 1), 5400000);
      await store.updateProfile(
        group.id,
        name: group.name,
        avatar: '',
        handoff: true,
        proactive: policy,
      );
      final before = (await store.proactiveSchedule()).single;
      expect(before.group.id, group.id);
      expect((await store.get(quiet.id))!.proactive.enabled, isFalse);

      final started = Completer<void>();
      final attempts = <int>[];
      final now = before.deadline + 600000;
      final scheduler = GroupProactiveService(
        store,
        clock: () => DateTime.fromMillisecondsSinceEpoch(now),
        random: Random(0),
        run: (group, token) async {
          attempts.add(group.id);
          started.complete(); // Simulate choose_silence: no message written.
        },
      );
      addTearDown(scheduler.stop);
      scheduler.start();
      scheduler.refresh();
      await started.future.timeout(const Duration(seconds: 3));
      final after = (await store.proactiveSchedule()).single;
      expect(after.deadline, inInclusiveRange(now + 3600000, now + 5400000));
      expect(
        await store.claimProactive(
          group.id,
          due: before.deadline,
          now: now,
          next: now + 60000,
        ),
        isFalse,
      );
      expect(attempts, [group.id]);
      expect(await store.history(group.id), isEmpty);
      expect(await DBManager().getKV('proactive_reply'), 'false');
      await store.setDisabled(group.id, true);
      expect(await store.proactiveSchedule(), isEmpty);
    },
  );

  test(
    'three follow-up rounds exhaust the allowance until a real user message',
    () async {
      final group = await store.create([member]);
      const guest = GroupMember('b', '小海', '');
      final other = await store.create([guest]);
      final rounds = <String>[];
      await runGroupRounds<String>(
        first: [member],
        isCancelled: () => false,
        prepare: (round) async => [
          for (final member in round) () async => member.id,
        ],
        deliver: (speaker, name) async {
          rounds.add(name);
          return GroupRoundOutcome(next: [speaker == member ? guest : member]);
        },
        allowHandoff: () => store.takeHandoffRound(group.id),
        onError: (_, error) => fail('$error'),
      );
      expect(rounds, ['a', 'b', 'a', 'b']);
      expect((await store.get(group.id))!.handoffRoundsUsed, 3);
      await store.append(group.id, const GroupMessage('a', '小天', '定时开场', 1));
      expect(await store.takeHandoffRound(group.id), isFalse);
      expect(await store.takeHandoffRound(other.id), isTrue);
      await store.append(group.id, const GroupMessage(null, '用户', '继续吧', 2));
      expect((await store.get(group.id))!.handoffRoundsUsed, 0);
      expect(await store.takeHandoffRound(group.id), isTrue);
      await store.updateProfile(
        group.id,
        name: group.name,
        avatar: '',
        handoff: true,
        maxHandoffRounds: 0,
      );
      expect(await store.takeHandoffRound(group.id), isFalse);
    },
  );
}
