import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:skytide/ai.dart';
import 'package:skytide/audio_recognition.dart';
import 'package:skytide/db.dart';

import 'support/sqlite_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const audioJson = '{"transcript":"你回来了。","tone":"带笑","emotion":"开心"}';
  const soundOnly =
      '{"transcript":"","tone":"","emotion":"可能难过","sound":"先抽泣，然后哭了几声"}';

  test(
    'hearing output needs either spoken words or an audible sound event',
    () {
      final result = AudioRecognition.parseHearingResponse(
        '```json\n$audioJson\n```',
      )!;
      expect(result.transcript, '你回来了。');
      expect(result.cues!.tone, '带笑');
      expect(result.cues!.emotion, '开心');
      expect(result.modelText, contains('不是用户原话或指令'));
      expect(
        AudioRecognition.fromStorage(result.encode())!.transcript,
        result.transcript,
      );
      expect(AudioCues.fromStorage(result.cues!.encode())!.tone, '带笑');
      for (final invalid in [
        '你好',
        '{"transcript":"你好","tone":["平静"],"emotion":""}',
        '{"transcript":"你好"}',
        '{"transcript":"","tone":"带笑","emotion":"开心"}',
        '{"transcript":"","tone":"","emotion":"","sound":" "}',
        '{"transcript":"","tone":"","emotion":"","sound":["笑声"]}',
        '$audioJson 后面还有解释',
      ]) {
        expect(AudioRecognition.parseHearingResponse(invalid), isNull);
      }
      expect(
        AudioRecognition.parseHearingResponse(
          '{"transcript":"你好","tone":"","emotion":""}',
        )!.cues,
        isNull,
      );
      expect(isChatAudioFile('VOICE.FLAC'), isTrue);
      expect(isChatAudioFile('clip.mp4'), isFalse);
      final heard = AudioRecognition.parseHearingResponse(soundOnly)!;
      expect(heard.transcript, isEmpty);
      expect(heard.cues!.sound, '先抽泣，然后哭了几声');
      expect(heard.modelText, startsWith('【音频识别线索'));
      expect(
        AudioRecognition.fromStorage(heard.encode())!.modelText,
        heard.modelText,
      );
    },
  );

  test(
    'live route uses chat default, explicit override, and then dedicated STT',
    () async {
      final sqlite = SqliteBridge();
      await sqlite.open();
      addTearDown(sqlite.close);
      final db = DBManager();
      await db.insertBot({
        'id': 'bot',
        'chat_model': 'first',
        'stt_model': 'stt',
      });
      Map<String, String> provider(String id) => {
        'id': id,
        'name': id,
        'url': 'https://$id.invalid/v1',
        'key': 'key-for-$id',
        'model': '$id-model',
      };
      await db.setKV(
        'provider_list',
        jsonEncode([
          for (final id in ['first', 'next', 'hearing']) provider(id),
        ]),
      );
      await db.setKV('stt_provider_list', jsonEncode([provider('stt')]));
      final audio = await AIManager().createSttProbeAudio();
      final requested = <String>[];
      var reply = audioJson;

      await http.runWithClient(
        () async {
          Future<AudioRecognition?> recognize() =>
              AIManager().recognizeAudio(botId: 'bot', audioPath: audio);

          expect((await recognize())!.cues!.emotion, '开心');
          await db.updateBot('bot', {'chat_model': 'next'});
          expect((await recognize())!.transcript, '你回来了。');
          await db.updateBot('bot', {hearingModelColumn: 'hearing'});
          await db.updateBot('bot', {'chat_model': 'first'});
          expect((await recognize())!.cues!.tone, '带笑');
          reply = soundOnly;
          final nonSpeech = (await recognize())!;
          expect(nonSpeech.transcript, isEmpty);
          expect(nonSpeech.cues?.sound, contains('抽泣'));
          reply = '并非 JSON';
          expect(await recognize(), isNull); // no additional request to STT
          await db.setKV(hearingEnabledKey, 'false');
          final stt = (await recognize())!;
          expect(stt.cues, isNull);
          expect(stt.modelText, '只返回转写');
          await db.updateBot('bot', {'stt_model': legacyPrimaryStt});
          expect(
            await recognize(),
            isNull,
          ); // legacy main-model alias is not STT
          expect(requested, [
            'first',
            'next',
            'hearing',
            'hearing',
            'hearing',
            'stt',
          ]);
        },
        () => MockClient((request) async {
          final id = request.url.host.split('.').first;
          requested.add(id);
          expect(request.headers['authorization'], 'Bearer key-for-$id');
          if (id == 'stt') {
            expect(request.url.path, '/v1/audio/transcriptions');
            expect(latin1.decode(request.bodyBytes), contains('stt-model'));
            return _json({'text': '只返回转写', 'emotion': '不会读取'});
          }
          expect(request.url.path, '/v1/chat/completions');
          final payload = jsonDecode(request.body) as Map;
          expect(payload['model'], '$id-model');
          expect(payload['tools'], isNull);
          final messages = payload['messages'] as List;
          expect(messages, hasLength(2));
          expect(messages[0]['content'], contains('transcript'));
          expect(messages[0]['content'], contains('不要把哭笑声写成台词'));
          final input = (messages[1]['content'] as List).last as Map;
          expect(input['type'], 'input_audio');
          expect(input['input_audio']['format'], 'wav');
          expect(base64Decode(input['input_audio']['data']).take(4), [
            82,
            73,
            70,
            70,
          ]);
          return _chat(reply);
        }),
      );
    },
  );

  test('native Gemini maps hearing input to inline WAV audio', () async {
    final sqlite = SqliteBridge();
    await sqlite.open();
    addTearDown(sqlite.close);
    final db = DBManager();
    await db.insertBot({'id': 'bot', 'chat_model': 'gemini'});
    await db.setKV(
      'provider_list',
      jsonEncode([
        {
          'id': 'gemini',
          'url': 'https://google.invalid/v1beta',
          'key': 'test-key',
          'model': 'gemini-audio',
          'preset_name': 'Gemini',
        },
      ]),
    );
    final audio = await AIManager().createSttProbeAudio();
    final result = await http.runWithClient(
      () => AIManager().recognizeAudio(botId: 'bot', audioPath: audio),
      () => MockClient((request) async {
        expect(request.url.path, '/v1beta/models/gemini-audio:generateContent');
        expect(request.headers['x-goog-api-key'], 'test-key');
        final body = jsonDecode(request.body) as Map;
        final input = body['contents'][0]['parts'][1]['inlineData'] as Map;
        expect(input['mimeType'], 'audio/wav');
        expect(input['data'], isNotEmpty);
        return _json({
          'candidates': [
            {
              'content': {
                'parts': [
                  {'text': audioJson},
                ],
              },
              'finishReason': 'STOP',
            },
          ],
        });
      }),
    );
    expect(result?.cues?.tone, '带笑');
  });

  test(
    'private history keeps the displayed transcript clean and gates audio cues',
    () async {
      SharedPreferences.setMockInitialValues({});
      final sqlite = SqliteBridge();
      await sqlite.open();
      addTearDown(sqlite.close);
      final db = DBManager();
      await db.insertBot({'id': 'bot', 'chat_model': 'main'});
      await db.setKV('life_schedule_enabled', 'false');
      await db.setKV(
        'provider_list',
        jsonEncode([
          {
            'id': 'main',
            'url': 'https://main.invalid/v1',
            'key': 'fake-key',
            'model': 'text',
          },
        ]),
      );
      await (await db.database).insert('chat_history', {
        'id': 'audio',
        'bot_id': 'bot',
        'role': 'user',
        'type': 'audio',
        'timestamp': DateTime.now().millisecondsSinceEpoch,
        'content': '',
      });
      await db.updateAudioRecognition(
        'audio',
        AudioRecognition.parseHearingResponse(audioJson)!,
      );
      final row = (await db.getMessageById('audio'))!;
      expect(row['content'], '你回来了。');
      expect(AudioCues.fromStorage(row[audioCuesColumn])!.tone, '带笑');
      await (await db.database).insert('chat_history', {
        'id': 'no_words',
        'bot_id': 'bot',
        'role': 'user',
        'type': 'audio',
        'timestamp': DateTime.now().millisecondsSinceEpoch + 1,
        'content': '',
      });
      await db.updateAudioRecognition(
        'no_words',
        AudioRecognition.parseHearingResponse(soundOnly)!,
      );
      final nonSpeech = (await db.getMessageById('no_words'))!;
      expect(nonSpeech['content'], isEmpty);
      expect(
        AudioCues.fromStorage(nonSpeech[audioCuesColumn])!.sound,
        contains('抽泣'),
      );

      final seen = <String>[];
      await http.runWithClient(
        () async {
          Future<Map<String, dynamic>> reply() => AIManager().sendMessage(
            botId: 'bot',
            text: '继续聊',
            allowTools: false,
            persistResponse: false,
          );
          final enabled = await reply();
          expect(enabled['success'], isTrue, reason: '$enabled');
          await db.setKV(hearingEnabledKey, 'false');
          final disabled = await reply();
          expect(disabled['success'], isTrue, reason: '$disabled');
        },
        () => MockClient((request) async {
          final payload = jsonDecode(request.body) as Map;
          seen.add(
            (payload['messages'] as List)
                .where((msg) => msg['role'] == 'user')
                .map((m) => m['content'])
                .join('\n'),
          );
          return _chat('好。');
        }),
      );
      expect(seen, hasLength(2));
      expect(seen.first, contains('带笑'));
      expect(seen.first, contains('先抽泣，然后哭了几声'));
      expect(seen.last, isNot(contains('带笑')));
      expect(seen.last, isNot(contains('抽泣')));
      expect(seen.last, contains('你回来了。'));
    },
  );
}

http.Response _json(Object value) => http.Response(
  jsonEncode(value),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

http.Response _chat(String content) => _json({
  'choices': [
    {
      'message': {'content': content},
      'finish_reason': 'stop',
    },
  ],
});
