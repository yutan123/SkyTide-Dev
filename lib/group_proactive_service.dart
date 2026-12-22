import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'ai.dart';
import 'bot_state.dart';
import 'coalesced_refresh.dart';
import 'db.dart';
import 'group_chat.dart';
import 'group_chat_runner.dart';
import 'group_chat_store.dart';

/// One app-wide timer; deadlines and round counts live in the group database.
/// An overdue deadline is claimed once on restart, without replaying old runs.
class GroupProactiveService {
  GroupProactiveService(
    this.store, {
    DateTime Function()? clock,
    Random? random,
    Future<void> Function(GroupChat, AICancellationToken)? run,
  }) : _clock = clock ?? DateTime.now,
       _random = random ?? Random(),
       _overrideRun = run;

  static final instance = GroupProactiveService(GroupChatStore.instance);
  final GroupChatStore store;
  final DateTime Function() _clock;
  final Random _random;
  final Future<void> Function(GroupChat, AICancellationToken)? _overrideRun;
  final status = ValueNotifier<int>(0);
  final _active = <int, ({AICancellationToken token, Future<void> done})>{};
  final _speakers = <int, String>{};
  final _manual = <int>{};
  late final _refresh = CoalescedRefresh(_tick);
  Timer? _timer;
  bool _started = false;

  AICancellationToken? tokenFor(int id) => _active[id]?.token;
  String? speakerFor(int id) => _speakers[id];

  void start() {
    if (!_started) {
      _started = true;
      GroupChatStore.scheduleRevision.addListener(refresh);
    }
    refresh();
  }

  Future<void> stop() async {
    if (!_started) return;
    _started = false;
    GroupChatStore.scheduleRevision.removeListener(refresh);
    _timer?.cancel();
    final active = _active.values.toList();
    for (final job in active) {
      job.token.cancel();
    }
    await Future.wait([_refresh.request(), for (final job in active) job.done]);
  }

  void refresh() {
    if (!_started) return;
    _timer?.cancel();
    unawaited(_refresh.request());
  }

  Future<void> beginManual(int id) async {
    _manual.add(id);
    final running = _active[id];
    running?.token.cancel();
    await running?.done;
  }

  void endManual(int id) {
    _manual.remove(id);
    refresh();
  }

  void cancel(int id) {
    final token = tokenFor(id);
    if (token == null || token.isCancelled) return;
    token.cancel();
    status.value++;
  }

  Future<void> _tick() async {
    if (!_started) return;
    try {
      final rows = await store.proactiveSchedule();
      if (!_started) return;
      final eligible = rows.map((item) => item.group.id).toSet();
      for (final id in _active.keys.toList()) {
        if (!eligible.contains(id)) cancel(id);
      }
      int? wake;
      for (final item in rows) {
        final group = item.group;
        final now = _clock().millisecondsSinceEpoch;
        var deadline = item.deadline;
        if (deadline <= now) {
          if (_manual.contains(group.id) || _active.containsKey(group.id)) {
            deadline = now + const Duration(seconds: 30).inMilliseconds;
          } else {
            final next = group.proactive.nextDeadline(now, _random.nextInt);
            if (await store.claimProactive(
              group.id,
              due: deadline,
              now: now,
              next: next,
            )) {
              if (!_started) return;
              if (!_manual.contains(group.id)) _launch(group);
              deadline = next;
            } else {
              continue; // A settings write changed the deadline; its revision refreshes us.
            }
          }
        }
        if (wake == null || deadline < wake) wake = deadline;
      }
      if (_started && wake != null) {
        final delay = max(0, wake - _clock().millisecondsSinceEpoch);
        _timer?.cancel();
        _timer = Timer(Duration(milliseconds: delay), refresh);
      }
    } catch (error) {
      debugPrint('[group_proactive] schedule failed: $error');
      if (_started) {
        _timer?.cancel();
        _timer = Timer(const Duration(minutes: 1), refresh);
      }
    }
  }

  void _launch(GroupChat group) {
    final id = group.id;
    final token = AICancellationToken(
      beforeRequest: () async {
        final current = await store.get(id);
        if (current == null || current.disabled || !current.proactive.enabled) {
          throw const AICancelledException();
        }
      },
    );
    final done = Future<void>.microtask(() async {
      try {
        await token.checkRequestAllowed();
        await (_overrideRun ?? _run)(group, token);
      } on AICancelledException {
        // Disabled, dissolved, stopped, or preempted by a user message.
      } catch (error) {
        debugPrint('[group_proactive] group $id: $error');
      } finally {
        _active.remove(id);
        _speakers.remove(id);
        status.value++;
        refresh();
      }
    });
    _active[id] = (token: token, done: done);
    status.value++;
  }

  Future<void> _run(GroupChat group, AICancellationToken token) async {
    final bots = {
      for (final row in await DBManager().getAllBots(throwOnError: true))
        if (!isBotDisabled(row['is_disabled'])) row['id'] as String: row,
    };
    await token.checkRequestAllowed();
    final fresh = await store.get(group.id);
    if (fresh == null) return;
    final members = [
      for (final id in fresh.memberIds)
        if (bots[id] case final bot?) GroupMember.fromBot(bot),
    ];
    if (members.isEmpty) return;
    final first = members[_random.nextInt(members.length)];
    var opening = true;
    await runGroupRounds<GroupSpeakerReply>(
      first: [first],
      isCancelled: () => token.isCancelled,
      prepare: (round) async {
        await token.checkRequestAllowed();
        final current = await store.get(group.id);
        if (current == null) throw const AICancelledException();
        _speakers[group.id] = round.map((m) => m.name).join('、');
        status.value++;
        final isOpening = opening;
        opening = false;
        return Future.wait([
          for (final member in round)
            prepareGroupSpeaker(
              store,
              current,
              member,
              members,
              bots[member.id]!,
              token,
              voice: false,
              addressed: false,
              canHandoff: current.canHandoff,
              proactive: isOpening,
            ),
        ]);
      },
      deliver: (member, result) => deliverGroupReply(
        group.id,
        member,
        result,
        token,
        (message) => appendGroupMessage(store, group.id, message),
      ),
      allowHandoff: () async {
        await token.checkRequestAllowed();
        return store.takeHandoffRound(group.id);
      },
      onError: (member, error) {
        if (error is! AICancelledException) {
          debugPrint(
            '[group_proactive] group ${group.id}, member ${member.id}: $error',
          );
        }
      },
    );
  }
}
