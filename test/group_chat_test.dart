import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skytide/ai_request_task.dart';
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
    'handoff can revisit earlier speakers but cannot repeat the same line',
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
      expect(turn.parse('{"message":"下一轮！","next":1}').text, isEmpty);
      final bounded = GroupTurn([a, b], budget: 2)
        ..start(a)
        ..start(b);
      expect(bounded.candidates, isEmpty);
      expect(() => bounded.start(a), throwsStateError);
    },
  );

  test('silence, malformed or multi-target decisions cannot dispatch', () {
    final turn = GroupTurn([a, b, c], budget: 3)..start(a);
    for (final slot in ['0', '3', '-1', '"1"', '[1,2]', 'null']) {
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
