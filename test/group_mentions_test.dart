import 'package:flutter_test/flutter_test.dart';
import 'package:skytide/group_chat.dart';
import 'package:skytide/group_chat_style.dart';
import 'package:skytide/group_mentions.dart';

const a = GroupMember('a', '小天', '');
const b = GroupMember('b', '小天 二号', '');
const c = GroupMember('c', '小海', '');

void main() {
  test(
    'recognizes a full name only with a space or at the end, including multi-word names',
    () {
      final roster = GroupMentionRoster([a, b, c]);
      const text = '一起玩 @小天 二号 @小海 来吗 @小天';
      final matches = roster.parse(text);
      expect(matches.map((m) => m.memberId), ['b', 'c', 'a']);
      expect(matches.map((m) => text.substring(m.start, m.end)), [
        '@小天 二号',
        '@小海',
        '@小天',
      ]);
      expect(roster.parse('@小天在吗 x@小海 @小海，'), isEmpty);
      expect(
        roster.parse('@小天 @小海 去玩 @小天').map((m) => m.memberId).toSet().toList(),
        ['a', 'c'],
      );
    },
  );

  test('picker filters prefixes, and duplicate names have precise labels', () {
    final roster = GroupMentionRoster([
      a,
      const GroupMember('a2', '小天', ''),
      c,
    ]);
    expect(roster.suggestions('hi @', 4)!.labels, ['小天（1）', '小天（2）', '小海']);
    expect(roster.suggestions('@小天', 3)!.labels, ['小天（1）', '小天（2）']);
    expect(roster.parse('@小天 请回答'), isEmpty);
    expect(roster.parse('@小天（2） 请回答').single.memberId, 'a2');
    expect(roster.suggestions('@小海 完成', 6), isNull);
  });

  test('persisted mention spans survive without the current roster', () {
    const text = '@小海 来玩';
    final data = GroupMentionRoster([
      a,
      b,
      c,
    ]).parse(text).map((m) => m.toJson()).toList();
    expect(GroupMention.decode(data, text).single.memberId, 'c');
    expect(
      GroupMention.decode([
        [0, 900, 'c'],
      ], text),
      isEmpty,
    );
  });

  test('explicit targets only include available mentioned bots in order', () {
    final mentions = GroupMentionRoster([a, b, c]).parse('@小海 @小天 @小海 来玩吗');
    expect(resolveGroupMentionTargets(mentions, [a, b, c]), [c, a]);
    expect(resolveGroupMentionTargets(mentions, [a, b]), [a]);
    expect(resolveGroupMentionTargets(mentions, [b]), isEmpty);
  });

  test(
    'private style derives aggregate traits and excludes non-style memories',
    () {
      final style = groupPrivateStyleHints([
        {'content': '嘿嘿私聊秘密一～'},
        {'content': '嘿嘿私聊秘密二～'},
        {'content': '嘿嘿私聊秘密三～'},
      ]);
      expect(style, contains('嘿嘿'));
      expect(style, contains('短句'));
      expect(style, contains('波浪号'));
      expect(style, isNot(contains('私聊秘密')));
      expect(
        groupStyleInstructions([
          {'category': '规则', 'title': '别提这件事', 'content': '私下约定'},
          {'category': '规则', 'title': '说话方式', 'content': '使用口语'},
          {'category': '表达风格', 'content': '不加句号'},
        ]),
        ['使用口语', '不加句号'],
      );
    },
  );
}
