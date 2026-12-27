import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'ai.dart';
import 'audio_recognition.dart';
import 'db.dart';
import 'group_chat.dart';
import 'group_chat_store.dart';
import 'plugin_service.dart';

typedef GroupSpeakerReply = ({GroupTurn turn, Map<String, dynamic> data});

Future<void> appendGroupMessage(
  GroupChatStore store,
  int groupId,
  GroupMessage message,
) async {
  final id = await store.append(groupId, message);
  final saved = await store.message(groupId, id);
  if (saved != null) {
    unawaited(
      PluginService.instance
          .groupMessageEvent(groupId, saved)
          .catchError((Object _) {}),
    );
  }
}

Future<GroupAttachment> saveGroupAttachment(
  int groupId,
  String kind,
  String source,
  String name, {
  String? batch,
}) async {
  final docs = await getApplicationDocumentsDirectory();
  final root = Directory(
    p.join(docs.path, GroupChatStore.mediaDirectory, '$groupId'),
  );
  await root.create(recursive: true);
  final dir = await root.createTemp('attachment_');
  final safeName = p
      .basename(name.replaceAll('\\', '/'))
      .replaceAll(RegExp(r'[^\w\u4e00-\u9fff. -]'), '_');
  final copy = await File(source).copy(
    p.join(
      dir.path,
      safeName.isEmpty || safeName == '.' || safeName == '..'
          ? 'attachment'
          : safeName,
    ),
  );
  return GroupAttachment(kind, copy.path, name, batch: batch);
}

Future<Future<GroupSpeakerReply> Function()> prepareGroupSpeaker(
  GroupChatStore store,
  GroupChat group,
  GroupMember member,
  List<GroupMember> members,
  Map<String, dynamic> bot,
  AICancellationToken token, {
  required bool voice,
  required bool addressed,
  required bool canHandoff,
  bool proactive = false,
  String? currentMediaBatch,
}) async {
  try {
    final groupId = group.id;
    final turn = GroupTurn(members, budget: canHandoff ? null : 1)
      ..start(member);
    final includeAudioCues =
        await DBManager().getKV(hearingEnabledKey) != 'false';
    final history = await store.contextHistory(
      groupId,
      groupContextBudget(bot),
      includeAudioCues: includeAudioCues,
    );
    final input = turn.input(
      speaker: member,
      groupName: group.name,
      history: history,
      voice: voice,
      initial: proactive,
      addressed: addressed,
      includeAudioCues: includeAudioCues,
    );
    return () async {
      token.throwIfCancelled();
      final child = AICancellationToken(
        beforeRequest: token.checkRequestAllowed,
      );
      final cancelled = Completer<Map<String, dynamic>>();
      void cancel() {
        child.cancel();
        cancelled.completeError(const AICancelledException());
      }

      final request = Future.any([
        cancelled.future,
        AIManager().sendMessage(
          botId: member.id,
          text: input,
          task: AIRequestTask.groupChat,
          groupId: groupId,
          groupAttachmentIds: {
            for (final message in history)
              if (message.attachment != null && message.id != null) message.id!,
          },
          currentMessageIds: {
            if (currentMediaBatch != null)
              for (final message in history)
                if (message.isUser &&
                    message.attachment?.batch == currentMediaBatch &&
                    message.id != null)
                  message.id.toString(),
          },
          cancellationToken: child,
        ),
      ]);
      token.addOnCancel(cancel);
      try {
        final result = await request.timeout(
          const Duration(minutes: 3),
          onTimeout: () {
            child.cancel();
            throw TimeoutException('群聊成员请求超时');
          },
        );
        return (turn: turn, data: result);
      } finally {
        token.removeOnCancel(cancel);
      }
    };
  } catch (error, stack) {
    return () async => Error.throwWithStackTrace(error, stack);
  }
}

Future<GroupRoundOutcome> deliverGroupReply(
  int groupId,
  GroupMember member,
  GroupSpeakerReply result,
  AICancellationToken token,
  Future<void> Function(GroupMessage) append, {
  Future<void> Function(String)? speak,
  void Function()? onBadAttachment,
}) async {
  await token.checkRequestAllowed();
  final data = result.data;
  if (data['group_silent'] == true) return const GroupRoundOutcome(stop: true);
  if (data['success'] != true) throw data['error'] ?? '请求失败';
  if (data['silent'] == true) return const GroupRoundOutcome();
  final reply = result.turn.parse(data['reply']?.toString() ?? '');
  final sources =
      data['search_sources'] as List<Map<String, String>>? ?? const [];
  if (reply.text.isNotEmpty || sources.isNotEmpty) {
    await append(
      GroupMessage(
        member.id,
        member.name,
        reply.text,
        DateTime.now().millisecondsSinceEpoch,
        sources: sources,
      ),
    );
  }
  final sticker = data['sticker'] as Map?;
  for (final item in [
    ('image', data['image_path'], '生成的图片'),
    ('sticker', sticker?['file_path'], '表情包'),
  ]) {
    final path = item.$2;
    if (path is! String || path.isEmpty) continue;
    token.throwIfCancelled();
    try {
      final media = await saveGroupAttachment(
        groupId,
        item.$1,
        path,
        '${item.$3}${p.extension(path)}',
      );
      token.throwIfCancelled();
      await append(
        GroupMessage(
          member.id,
          member.name,
          '',
          DateTime.now().millisecondsSinceEpoch,
          attachment: media,
        ),
      );
    } on FileSystemException {
      onBadAttachment?.call();
    }
  }
  if (reply.text.isNotEmpty) await speak?.call(reply.text);
  return GroupRoundOutcome(
    next: reply.nextSpeakers,
    stop: isGroupConversationEnding(reply.text),
  );
}
