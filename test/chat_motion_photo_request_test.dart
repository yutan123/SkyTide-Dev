import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:skytide/ai.dart';
import 'package:skytide/chat_motion_photo.dart';
import 'package:skytide/db.dart';
import 'package:skytide/group_chat.dart';
import 'package:skytide/group_chat_runner.dart';
import 'package:skytide/group_chat_store.dart';

import 'support/motion_photo_fixture.dart';
import 'support/sqlite_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'first group round sends the embedded clip, later rounds keep its reference',
    () async {
      SharedPreferences.setMockInitialValues({});
      final bridge = SqliteBridge();
      await bridge.open();
      addTearDown(bridge.close);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const ffmpeg = MethodChannel('flutter.arthenica.com/ffmpeg_kit');
      const events = MethodChannel('flutter.arthenica.com/ffmpeg_kit_event');
      messenger.setMockMethodCallHandler(events, (_) async => null);
      messenger.setMockMethodCallHandler(
        ffmpeg,
        (call) async => switch (call.method) {
          'getLogLevel' => 32,
          'getPlatform' || 'getArch' || 'getPackageName' => 'test',
          'isLTSBuild' => false,
          'setLogLevel' ||
          'enableRedirection' ||
          'mediaInformationSessionExecute' => null,
          'mediaInformationSession' => {'sessionId': 1},
          'getMediaInformation' => {
            'format': {'duration': '1.5'},
            'streams': [
              {'codec_type': 'video', 'codec_name': 'h264'},
            ],
          },
          _ => throw StateError('Unexpected FFmpeg method: ${call.method}'),
        },
      );
      addTearDown(() {
        messenger.setMockMethodCallHandler(ffmpeg, null);
        messenger.setMockMethodCallHandler(events, null);
      });

      final db = DBManager();
      const bot = GroupMember('bot', '小天', '');
      await db.insertBot({
        'id': bot.id,
        'name': bot.name,
        'chat_model': 'chat',
        'video_model': 'video',
      });
      await db.setKV(
        'provider_list',
        jsonEncode([
          for (final id in ['chat', 'video'])
            {
              'id': id,
              'name': id,
              'model': id,
              'key': 'test',
              'url': 'https://$id.invalid/v1',
            },
        ]),
      );
      final docs = await getApplicationDocumentsDirectory();
      final clip = motionClip();
      final original = await File(
        '${docs.path}/only-photo.jpg',
      ).writeAsBytes(legacyMotionJpeg(clip));
      final store = GroupChatStore.instance;
      final group = await store.create([bot]);
      final id = await store.append(
        group.id,
        GroupMessage(
          null,
          '我',
          '看动作',
          1,
          attachment: GroupAttachment(
            chatLivePhotoType,
            original.path,
            'photo.jpg',
            batch: 'one',
          ),
        ),
      );
      final config = (await db.getBotById(bot.id))!;
      var videoRequests = 0;
      var chatRequests = 0;
      await http.runWithClient(
        () async {
          for (final batch in ['one', null]) {
            final run = await prepareGroupSpeaker(
              store,
              group,
              bot,
              [bot],
              config,
              AICancellationToken(),
              voice: false,
              addressed: false,
              canHandoff: false,
              currentMediaBatch: batch,
            );
            final result = await run();
            expect(result.data['success'], isTrue, reason: '${result.data}');
          }
        },
        () => MockClient((request) async {
          final data = jsonDecode(request.body) as Map;
          final part = (data['messages'] as List).last['content'];
          String response;
          if (request.url.host == 'video.invalid') {
            videoRequests++;
            expect(part[1]['type'], 'video_url');
            expect(
              part[1]['video_url']['url'],
              'data:video/mp4;base64,${base64Encode(clip)}',
            );
            response = '向左挥手';
          } else {
            chatRequests++;
            final sent = jsonEncode(part);
            expect(sent, contains(livePhotoReference(id, group: true)));
            expect(sent, isNot(contains('image_url')));
            expect(sent.contains('向左挥手'), chatRequests == 1);
            response = '{"message":"看到了","next":null}';
          }
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': response},
                  'finish_reason': 'stop',
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      expect(videoRequests, 1);
      expect(chatRequests, 2);
    },
  );
}
