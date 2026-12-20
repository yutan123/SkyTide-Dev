import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:skytide/ai.dart';
import 'package:skytide/db.dart';
import 'package:skytide/group_chat.dart';
import 'package:skytide/group_chat_store.dart';

import 'support/sqlite_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'group request uses the bot model, with only the silence tool and no private transcript',
    () async {
      SharedPreferences.setMockInitialValues({});
      final bridge = SqliteBridge();
      await bridge.open();
      addTearDown(bridge.close);
      final db = DBManager();
      await db.setKV('inner_thought_enabled', 'true');
      await db.setKV('jarvis_enabled', 'true');
      await db.insertBot({
        'id': 'a',
        'name': '甲',
        'desc': '独立人设',
        'prompt': '短句',
        'chat_model': 'p',
      });
      await db.setKV(
        'provider_list',
        jsonEncode([
          {
            'id': 'p',
            'name': '测试服务',
            'url': 'https://group.invalid/v1',
            'key': 'test',
            'model': 'bot-specific-model',
          },
        ]),
      );
      final database = await db.database;
      await database.insert('chat_history', {
        'id': 'private',
        'bot_id': 'a',
        'role': 'user',
        'content': 'only-in-private-chat',
        'timestamp': 1,
      });
      for (var i = 0; i < 3; i++) {
        await database.insert('chat_history', {
          'id': 'sample-$i',
          'bot_id': 'a',
          'role': 'assistant',
          'type': 'text',
          'content': '嗯哼，秘密地点$i～',
          'timestamp': i + 2,
        });
      }
      await database.insert('memories', {
        'id': 'style',
        'bot_id': 'a',
        'title': '说话方式',
        'category': '规则',
        'content': '用轻松口吻说话',
        'timestamp': 1,
      });
      await database.insert('memories', {
        'id': 'private-fact',
        'bot_id': 'a',
        'category': '记忆',
        'content': '不应发到群聊的私人记忆',
        'timestamp': 2,
      });
      const a = GroupMember('a', '甲', '');
      final turn = GroupTurn([a], budget: 1)..start(a);
      final payloads = <Map<String, dynamic>>[];
      final result = await http.runWithClient(
        () => AIManager().sendMessage(
          botId: a.id,
          task: AIRequestTask.groupChat,
          text: turn.input(
            speaker: a,
            groupName: '测试群',
            history: const [GroupMessage(null, '我', 'only-in-group-chat', 1)],
            voice: false,
            initial: false,
          ),
        ),
        () => MockClient((request) async {
          payloads.add(
            jsonDecode(utf8.decode(request.bodyBytes)) as Map<String, dynamic>,
          );
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': '{"message":"大家好","next":1}'},
                  'finish_reason': 'stop',
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      expect(result['success'], isTrue, reason: '$result');
      expect(turn.parse(result['reply'] as String).next, isNull);
      expect(payloads, hasLength(1));
      expect(payloads.single['model'], 'bot-specific-model');
      expect(
        (payloads.single['tools'] as List).map((t) => t['function']['name']),
        ['choose_silence'],
      );
      final sent = jsonEncode(payloads.single['messages']);
      expect(sent, contains('only-in-group-chat'));
      expect(sent, contains('独立人设'));
      expect(sent, contains('嗯哼'));
      expect(sent, contains('用轻松口吻说话'));
      expect(sent, isNot(contains('only-in-private-chat')));
      expect(sent, isNot(contains('秘密地点')));
      expect(sent, isNot(contains('不应发到群聊的私人记忆')));
      expect(sent, isNot(contains('<inner_thought>')));
      expect(await database.query('chat_history'), hasLength(4));
    },
  );

  test(
    'shared history is budgeted per bot; native group silence stops without a follow-up',
    () async {
      SharedPreferences.setMockInitialValues({});
      final bridge = SqliteBridge();
      await bridge.open();
      addTearDown(bridge.close);
      final db = DBManager();
      const a = GroupMember('a', '甲', '');
      const b = GroupMember('b', '乙', '');
      for (final (member, budget) in [(a, 10000), (b, 20000)]) {
        await db.insertBot({
          'id': member.id,
          'name': member.name,
          'chat_model': 'p',
          'max_tokens': budget,
        });
      }
      await db.setKV(
        'provider_list',
        jsonEncode([
          {
            'id': 'p',
            'name': '测试',
            'url': 'https://group.invalid/v1',
            'key': 'test',
            'model': 'model',
          },
        ]),
      );
      final store = GroupChatStore.instance;
      final group = await store.create([a, b]);
      final database = await db.database;
      for (var i = 0; i < 400; i++) {
        await database.insert(GroupChatStore.messagesTable, {
          'group_id': group.id,
          'sender_id': i.isEven ? 'b' : null,
          'sender_name': '成员',
          'body': '第$i条：${'中文示例' * 20}',
          'created_at': i,
        });
      }
      await store.append(group.id, const GroupMessage(null, '我', '别说了', 401));
      final payloads = <Map<String, dynamic>>[];
      for (final (member, budget) in [(a, 10000), (b, 20000)]) {
        final turn = GroupTurn([a, b], budget: 4)..start(member);
        final history = await store.contextHistory(group.id, budget);
        final result = await http.runWithClient(
          () => AIManager().sendMessage(
            botId: member.id,
            task: AIRequestTask.groupChat,
            text: turn.input(
              speaker: member,
              groupName: group.name,
              history: history,
              voice: false,
              initial: false,
            ),
          ),
          () => MockClient((request) async {
            payloads.add(
              jsonDecode(utf8.decode(request.bodyBytes))
                  as Map<String, dynamic>,
            );
            return http.Response(
              jsonEncode({
                'choices': [
                  {
                    'message': {
                      'content': '好的',
                      'tool_calls': [
                        {
                          'id': 'silence-1',
                          'type': 'function',
                          'function': {
                            'name': 'choose_silence',
                            'arguments': '{"scope":"group"}',
                          },
                        },
                      ],
                    },
                    'finish_reason': 'tool_calls',
                  },
                ],
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }),
        );
        expect(result['group_silent'], isTrue, reason: '$result');
        expect(result['reply'], isEmpty);
      }
      expect(payloads, hasLength(2));
      List<dynamic> historyOf(Map<String, dynamic> payload) {
        final last = (payload['messages'] as List).last;
        final input = jsonDecode(last['content'] as String);
        return input['history'] as List;
      }

      expect(
        historyOf(payloads[1]).length,
        greaterThan(historyOf(payloads[0]).length),
      );
      for (var i = 0; i < payloads.length; i++) {
        final payload = payloads[i];
        expect(historyOf(payload).last['text'], '别说了');
        expect(
          (payload['messages'] as List).fold<int>(
                0,
                (sum, message) =>
                    sum + estimateTokens(message['content'] as String),
              ) +
              estimateTokens(jsonEncode(payload['tools'])) +
              (payload['max_tokens'] as int),
          lessThanOrEqualTo((i + 1) * 10000),
        );
      }
      expect(await store.history(group.id, limit: 402), hasLength(401));
      for (var i = 0; i < 3; i++) {
        await store.append(
          group.id,
          GroupMessage('b', '乙', '接龙' * 600, 402 + i),
        );
      }
      final shortWindow = await store.contextHistory(group.id, 500);
      expect(shortWindow.first.text, '别说了');
      expect(shortWindow.last.senderId, 'b');
    },
  );
  test(
    'group tools reject foreign attachments and never expose private tools',
    () async {
      SharedPreferences.setMockInitialValues({});
      final bridge = SqliteBridge();
      await bridge.open();
      addTearDown(bridge.close);
      final db = DBManager();
      const actor = GroupMember('member', '甲', '');
      await db.insertBot({
        'id': actor.id,
        'name': actor.name,
        'chat_model': 'p',
      });
      await db.setKV(
        'provider_list',
        jsonEncode([
          {
            'id': 'p',
            'name': '测试',
            'url': 'https://group.invalid/v1',
            'key': 'test',
            'model': 'chat-model',
          },
        ]),
      );
      await db.setKV('web_search_enabled', 'true');
      await db.setKV('web_search_api_key', 'key');
      final store = GroupChatStore.instance;
      final group = await store.create([actor]);
      final other = await store.create([actor]);
      final foreign = await store.append(
        other.id,
        const GroupMessage(
          null,
          '我',
          'foreign-only',
          1,
          attachment: GroupAttachment('file', '/must-not-open.txt', 'Secret'),
        ),
      );
      await store.append(group.id, const GroupMessage(null, '我', '当前发言', 2));
      final history = await store.history(group.id);
      final turn = GroupTurn([actor], budget: 1)..start(actor);
      final payloads = <Map<String, dynamic>>[];
      final response = await http.runWithClient(
        () => AIManager().sendMessage(
          botId: actor.id,
          task: AIRequestTask.groupChat,
          groupId: group.id,
          groupAttachmentIds: {foreign},
          text: turn.input(
            speaker: actor,
            groupName: group.name,
            history: history,
            voice: false,
            initial: false,
          ),
        ),
        () => MockClient((request) async {
          payloads.add(
            jsonDecode(utf8.decode(request.bodyBytes)) as Map<String, dynamic>,
          );
          final first = payloads.length == 1;
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': first
                      ? {
                          'content': '',
                          'tool_calls': [
                            {
                              'id': 'call-file',
                              'type': 'function',
                              'function': {
                                'name': 'read_chat_file',
                                'arguments': jsonEncode({
                                  'file_number': foreign,
                                }),
                              },
                            },
                          ],
                        }
                      : {'content': '{"message":"找不到附件","next":null}'},
                  'finish_reason': first ? 'tool_calls' : 'stop',
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      expect(response['success'], true, reason: '$response');
      final names = (payloads.first['tools'] as List).map(
        (tool) => tool['function']['name'],
      );
      expect(
        names,
        containsAll([
          'choose_silence',
          'web_search',
          'read_chat_file',
          'inspect_image',
          'view_video',
        ]),
      );
      expect(
        names,
        isNot(
          contains(
            anyOf(
              'skytide_edit',
              'skytide_ask_user',
              'search_memory',
              'initiate_voice_call',
            ),
          ),
        ),
      );
      final sent = jsonEncode(payloads);
      expect(sent, contains('文件编号不在当前上下文中'));
      expect(sent, isNot(contains('foreign-only')));
      expect(sent, isNot(contains('must-not-open.txt')));
      expect(await (await db.database).query('chat_history'), isEmpty);
    },
  );
}
