import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skytide/ai_request_task.dart';
import 'package:skytide/audio_recognition.dart';
import 'package:skytide/group_chat.dart';

const a = GroupMember('a', '小天', '');
const b = GroupMember('b', '小海', '');
const c = GroupMember('c', '小云', '');
const d = GroupMember('d', '小风', '');

void main() {
  test('single member and default mode do not dispatch handoffs', () {
    final turn = GroupTurn([a], budget: 1);
    expect(turn.first(previous: 'a'), a);
    turn.start(a);
    expect(turn.candidates, isEmpty);
    expect(turn.parse('{"message":"你好","next":1}').next, isNull);
    expect(() => turn.start(a), throwsStateError);
    final many = GroupTurn([a, b, c], budget: 1)..start(a);
    expect(many.parse('{"message":"你好","next":1}').next, isNull);
  });

  test('round robin and manual selection choose exactly one member', () {
    final turn = GroupTurn([a, b, c], budget: 3);
    expect(turn.first(), a);
    expect(turn.first(previous: 'b'), c);
    expect(turn.first(previous: 'c'), a);
    expect(turn.first(target: 'b', previous: 'b'), b);
    expect(turn.first(target: 'removed'), isNull);
    expect(GroupTurn([], budget: 1).first(), isNull);
  });

  test(
    'handoff can revisit earlier speakers and repeat lines during games',
    () {
      final turn = GroupTurn([a, b, c, d], budget: 99)..start(a);
      expect(turn.parse('{"message":"小云呢？","next":2}').next, c);
      turn.start(c);
      expect(turn.candidates, [a, b, d]);
      expect(() => turn.start(c), throwsStateError);
      expect(turn.parse('{"message":"小天接龙","next":1}').next, a);
      turn.start(a);
      expect(turn.parse('{"message":"下一轮","next":3}').next, d);
      turn.start(d);
      expect(turn.parse('{"message":"下一轮！","next":1}').next, a);
      final bounded = GroupTurn([a, b], budget: 2)
        ..start(a)
        ..start(b);
      expect(bounded.candidates, isEmpty);
      expect(() => bounded.start(a), throwsStateError);
    },
  );

  test('silence and malformed decisions cannot dispatch', () {
    final turn = GroupTurn([a, b, c], budget: 3)..start(a);
    for (final slot in ['0', '3', '-1', '"1"', '[1,"2"]', 'null']) {
      expect(turn.parse('{"message":"你好","next":$slot}').next, isNull);
    }
    expect(turn.parse('{"message":"","next":1}').next, isNull);
    expect(
      turn
          .parse('{"message":"[inner_thought]私密[/inner_thought]","next":1}')
          .next,
      isNull,
    );
    expect(() => turn.parse('{"next":1}'), throwsFormatException);
    expect(() => turn.parse('not JSON'), throwsFormatException);
  });

  test(
    'multi-target routes deduplicate, exclude self, and stop on a clear ending',
    () {
      final turn = GroupTurn([a, b, c, d])..start(a);
      expect(turn.parse('{"message":"一起接龙","next":[2,1,2,17]}').nextSpeakers, [
        c,
        b,
      ]);
      expect(
        turn.parse('{"message":"我先不聊了。","next":[1,2]}').nextSpeakers,
        isEmpty,
      );
      expect(turn.parse('{"message":"他说不聊了，你接着说","next":2}').next, c);
    },
  );

  test(
    'rounds wait for all responses, even failures, before routing',
    () async {
      final slow = Completer<String>();
      final fast = Completer<String>();
      final broken = Completer<String>();
      final started = <String>[];
      final delivered = <String>[];
      final errors = <String>[];
      final running = runGroupRounds<String>(
        first: [a, b, c],
        isCancelled: () => false,
        prepare: (round) async => [
          for (final member in round)
            () {
              started.add(member.id);
              return switch (member.id) {
                'a' => slow.future,
                'b' => fast.future,
                'c' => broken.future,
                _ => Future.value('finished'),
              };
            },
        ],
        deliver: (member, reply) async {
          delivered.add(member.id);
          return GroupRoundOutcome(next: member.id == 'd' ? [] : [d]);
        },
        onError: (member, _) => errors.add(member.id),
      );
      await Future<void>.delayed(Duration.zero);
      expect(started, ['a', 'b', 'c']);
      fast.complete('fast');
      slow.complete('slow');
      await Future<void>.delayed(Duration.zero);
      expect(started, ['a', 'b', 'c']);
      broken.completeError(TimeoutException('timeout'));
      await running;
      expect(started, ['a', 'b', 'c', 'd']);
      expect(delivered, ['a', 'b', 'd']);
      expect(errors, ['c']);
    },
  );

  test(
    'routing has no round cap; model stop and user cancellation halt it',
    () async {
      for (final cancelInstead in [false, true]) {
        var count = 0;
        var cancelled = false;
        await runGroupRounds<int>(
          first: [a],
          isCancelled: () => cancelled,
          prepare: (round) async => [
            for (final _ in round) () async => ++count,
          ],
          deliver: (member, sequence) async {
            cancelled = sequence == 64 && cancelInstead;
            return GroupRoundOutcome(
              stop: sequence == 64 && !cancelInstead,
              next: [member == a ? b : a],
            );
          },
          onError: (_, error) => fail('$error'),
        );
        expect(count, 64);
      }
    },
  );

  test(
    'isolated task keeps identities without imposing a fixed message count',
    () {
      final turn = GroupTurn([a, b], budget: 2)..start(a);
      final history = [
        for (var i = 0; i < 242; i++) GroupMessage(null, '用户', '用户 $i', i),
        const GroupMessage('b', '小海', '我在', 242),
      ];
      final input =
          jsonDecode(
                turn.input(
                  speaker: a,
                  groupName: '群',
                  history: history,
                  voice: false,
                  initial: false,
                ),
              )
              as Map;
      final lines = input['history'] as List;
      expect(lines, hasLength(243));
      expect(lines.first, {'id': null, 'name': '用户', 'text': '用户 0'});
      expect(lines.last, {'id': 'b', 'name': '小海', 'text': '我在'});
      expect(input['handoff_options'], [
        {'slot': 1, 'id': 'b', 'name': '小海'},
      ]);
      const task = AIRequestTask.groupChat;
      expect(task.internal, true);
      expect(task.needsHistory, false);
      expect(task.needsProfile, false);
      expect(task.needsWorldBook, false);
      expect(
        shouldIncludeInnerThought(task: task, settingEnabled: true),
        false,
      );
      expect(
        validateInternalTaskOutput(
          task,
          ' ```json\n{"message":"hi","next":null}\n``` ',
        ),
        '{"message":"hi","next":null}',
      );
    },
  );

  test('long audio transcripts are trimmed to the group context budget', () {
    final audio = AudioRecognition.parseHearingResponse(
      jsonEncode({'transcript': '一段很长的录音' * 200, 'tone': '轻声', 'emotion': ''}),
    )!;
    final input = (GroupTurn([a])..start(a)).input(
      speaker: a,
      groupName: '群',
      history: [
        GroupMessage(
          null,
          '我',
          '听一下',
          1,
          attachment: const GroupAttachment(
            'audio',
            '/tmp/test.wav',
            'test.wav',
          ),
          audioRecognition: audio,
        ),
      ],
      voice: false,
      initial: false,
    );
    final fitted = GroupTurn.fitContext(
      input,
      budget: 380,
      countTokens: (s) => s.runes.length,
    );
    expect(fitted.runes.length, lessThanOrEqualTo(380));
    final entry = (jsonDecode(fitted)['history'] as List).single as Map;
    expect(entry['text'], '听一下');
    expect(entry['audio_transcript'], isNotEmpty);
    expect(entry['audio_transcript'], isNot(audio.transcript));
    expect(entry, isNot(contains('audio_cues')));
  });

  test(
    'auto routing uses addressed names and answers to the last question',
    () {
      final turn = GroupTurn([a, b, c], budget: 4);
      expect(turn.first(text: '小海，轮到你了'), b);
      expect(
        turn.first(
          previous: 'b',
          text: '好',
          last: const GroupMessage('b', '小海', '我们开始？', 1),
        ),
        b,
      );
      expect(isGroupStopRequest('你们都别说了！'), true);
      expect(isGroupStopRequest('别说了这句台词是他的口头禅'), false);
    },
  );
}
