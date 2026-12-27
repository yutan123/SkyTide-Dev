import 'dart:convert';

import 'assistant_markup.dart';
import 'audio_recognition.dart';
import 'chat_motion_photo.dart';
import 'group_mentions.dart';

class GroupMember {
  const GroupMember(this.id, this.name, this.avatar);

  factory GroupMember.fromBot(Map<String, dynamic> bot) => GroupMember(
    bot['id'] as String,
    bot['name']?.toString() ?? '机器人',
    bot['avatar']?.toString() ?? '',
  );

  final String id, name, avatar;
}

class GroupMessage {
  const GroupMessage(
    this.senderId,
    this.senderName,
    this.text,
    this.time, {
    this.mentions = const [],
    this.id,
    this.attachment,
    this.sources = const [],
    this.cardJson,
    this.audioRecognition,
  });

  final int? id;
  final String? cardJson;
  final GroupAttachment? attachment;
  final AudioRecognition? audioRecognition;
  final List<Map<String, String>> sources;
  final String? senderId;
  final String senderName, text;
  final int time;
  final List<GroupMention> mentions;
  bool get isUser => senderId == null;
}

class GroupAttachment {
  const GroupAttachment(this.kind, this.path, this.name, {this.batch});

  static const kinds = {
    'image',
    'sticker',
    'video',
    'file',
    'audio',
    chatLivePhotoType,
  };
  final String kind, path, name;
  final String? batch;

  GroupAttachment withPath(String value) =>
      GroupAttachment(kind, value, name, batch: batch);

  Map<String, String> toJson() => {
    'kind': kind,
    'path': path,
    'name': name,
    if (batch != null) 'batch': batch!,
  };

  static GroupAttachment? decode(Object? value) {
    if (value is! Map) return null;
    final kind = value['kind'], path = value['path'], name = value['name'];
    if (!kinds.contains(kind) ||
        path is! String ||
        path.isEmpty ||
        name is! String ||
        name.isEmpty)
      return null;
    final batch = value['batch'];
    return GroupAttachment(
      kind as String,
      path,
      name,
      batch: batch is String && batch.isNotEmpty ? batch : null,
    );
  }
}

int groupContextBudget(Map<String, dynamic> bot) =>
    (bot['max_tokens'] as int? ?? 10000).clamp(1000, 128000);

bool isGroupStopRequest(String text) => RegExp(
  r'^(?:(?:请)?(?:大家|你们|所有人|全群)(?:都)?[，,\s]*)?(?:请)?(?:先)?(?:别说了|不要说了|别聊了|不要聊了|停止聊天|安静(?:一下)?|暂停(?:一下)?|都闭嘴)[。！!，,\s]*$',
).hasMatch(text.trim());

class GroupProactivePolicy {
  const GroupProactivePolicy({
    this.enabled = false,
    this.minMinutes = 60,
    this.maxMinutes = 90,
  });

  static const maxIntervalMinutes = 1440;
  final bool enabled;
  final int minMinutes, maxMinutes;

  bool get isValid =>
      minMinutes >= 1 &&
      minMinutes <= maxMinutes &&
      maxMinutes <= maxIntervalMinutes;

  int nextDeadline(int now, int Function(int) randomIndex) =>
      now +
      Duration(
        minutes: minMinutes + randomIndex(maxMinutes - minMinutes + 1),
      ).inMilliseconds;
}

// Routing slots are per request; the store enforces the group-wide allowance.
class GroupTurn {
  static const outputReserve = 512;

  GroupTurn(List<GroupMember> members, {this.budget})
    : assert(budget == null || budget > 0),
      members = List.unmodifiable(members);

  final List<GroupMember> members;
  final int? budget;
  int _requests = 0;
  GroupMember? _current;

  GroupMember? first({
    String? target,
    String? previous,
    String? text,
    GroupMessage? last,
  }) {
    if (members.isEmpty) return null;
    if (target != null) {
      for (final member in members) {
        if (member.id == target) return member;
      }
      return null;
    }
    GroupMember? calledByQuestion(String? line, {String? exclude}) {
      if (line == null) return null;
      final ordered = members.where((m) => m.id != exclude).toList()
        ..sort((a, b) => b.name.length.compareTo(a.name.length));
      for (final member in ordered) {
        final name = member.name.trim();
        if (name.isEmpty) continue;
        final escaped = RegExp.escape(name);
        if (RegExp(
          '^$escaped(?:[，,:：\\s]|呢[？?]?)|$escaped'
          r'[？?]$|^(?:接下来|现在)?(?:该|轮到)\s*'
          '$escaped'
          r'\s*(?:了|接龙|发言|出牌)?[。！!？?]*$',
        ).hasMatch(line.trim())) {
          return member;
        }
      }
      return null;
    }

    final direct = calledByQuestion(text);
    if (direct != null) return direct;
    if (text != null &&
        last != null &&
        !last.isUser &&
        (last.text.endsWith('？') || last.text.endsWith('?')) &&
        RegExp(
          r'^(?:是|不是|好[啊呀的]?|可以|行|不行|嗯+|对|不对|没有|有)[。！!\s]*$',
        ).hasMatch(text)) {
      for (final member in members) {
        if (member.id == last.senderId) return member;
      }
    }
    if (text == null && last != null) {
      final next = calledByQuestion(last.text, exclude: last.senderId);
      if (next != null) return next;
    }
    final index = members.indexWhere((m) => m.id == previous);
    return members[(index + 1) % members.length];
  }

  void start(GroupMember speaker) {
    if ((budget != null && _requests >= budget!) ||
        !members.any((member) => member.id == speaker.id) ||
        _current?.id == speaker.id) {
      throw StateError('该轮发言者不在群内、试图交接给自己或本轮不允许继续交接');
    }
    _requests++;
    _current = speaker;
  }

  List<GroupMember> get candidates => (budget != null && _requests >= budget!)
      ? const []
      : members.where((m) => m.id != _current?.id).toList();

  String input({
    required GroupMember speaker,
    required String groupName,
    required List<GroupMessage> history,
    required bool voice,
    required bool initial,
    bool addressed = false,
    bool includeAudioCues = true,
  }) {
    final replyTo = addressed
        ? history.where((m) => m.isUser).lastOrNull
        : null;
    return jsonEncode({
      'group': groupName,
      'you': {'id': speaker.id, 'name': speaker.name},
      'members': [
        for (final m in members) {'id': m.id, 'name': m.name},
      ],
      'mode': voice ? '语音通话' : '文字聊天',
      'action': addressed
          ? '用户明确点名了你，请直接回应 reply_to_this 标记的消息；不要替别人回答或交接'
          : initial
          ? '这次是你在群里主动发起话题，不是在回复一条新用户消息。参考最近的群聊自然开口；没有合适的话题、群里需要安静时，调用 choose_silence（scope: self），不要发送占位或解释。'
          : '接续当前上下文',
      'history': [
        for (final message in history)
          historyEntry(
            message,
            replyToThis: identical(message, replyTo),
            includeAudioCues: includeAudioCues,
          ),
      ],
      // Integer slots avoid model typos in long database IDs.
      'handoff_options': [
        for (final (i, m) in candidates.indexed)
          {'slot': i + 1, 'id': m.id, 'name': m.name},
      ],
    });
  }

  static Map<String, Object?> historyEntry(
    GroupMessage message, {
    bool replyToThis = false,
    bool includeAudioCues = true,
  }) => {
    'id': message.senderId,
    'name': message.isUser ? '用户' : message.senderName,
    'text': message.text,
    if (message.attachment case final attachment?)
      'attachment': {
        'kind': attachment.kind,
        'name': attachment.name,
        if (attachment.kind != 'audio' && message.id != null)
          'reference': switch (attachment.kind) {
            chatLivePhotoType => livePhotoReference(message.id!, group: true),
            'video' => 'VID-group_${message.id}',
            _ => message.id,
          },
      },
    if (message.audioRecognition case final audio? when message.isUser) ...{
      if (message.attachment?.kind == 'audio' && audio.transcript.isNotEmpty)
        'audio_transcript': audio.transcript,
      if (includeAudioCues && audio.cues != null)
        'audio_cues': audio.cues!.toJson(),
    },
    if (replyToThis) 'reply_to_this': true,
    if (message.mentions.isNotEmpty)
      'mentions': message.mentions.map((m) => m.memberId).toSet().toList(),
  };

  /// Trim the serialized history after accounting for the request's actual prompts.
  static String fitContext(
    String input, {
    required int budget,
    required int Function(String) countTokens,
  }) {
    final data = jsonDecode(input) as Map<String, dynamic>;
    final history = (data['history'] as List).cast<Map<String, dynamic>>();
    String encode(Iterable<Map<String, dynamic>> entries) =>
        jsonEncode({...data, 'history': entries.toList()});
    final kept = <Map<String, dynamic>>[];
    var remaining = budget - countTokens(encode(const []));
    final requiredUser = history.lastWhere(
      (m) => m['id'] == null,
      orElse: () => const {},
    );
    Map<String, dynamic> fitEntry(Map<String, dynamic> entry, int limit) {
      if (countTokens(jsonEncode(entry)) + 1 <= limit) return entry;
      final fields = [
        'text',
        if (entry['audio_transcript'] is String) 'audio_transcript',
      ];
      final fitted = {...entry, for (final field in fields) field: ''};
      // Prefer the user's actual words over the acoustic inference when tight.
      fitted.remove('audio_cues');
      void fitText(String text, void Function(String) write) {
        final runes = text.runes.toList();
        var low = 0;
        var high = runes.length;
        while (low < high) {
          final mid = (low + high + 1) ~/ 2;
          write(String.fromCharCodes(runes.take(mid)));
          if (countTokens(jsonEncode(fitted)) + 1 <= limit) {
            low = mid;
          } else {
            high = mid - 1;
          }
        }
        write(String.fromCharCodes(runes.take(low)));
      }

      for (final field in fields) {
        fitText(entry[field] as String, (value) => fitted[field] = value);
      }
      // For a sound-only message there are no spoken words to prioritize.
      if (entry['audio_cues'] case {
        'sound': final String sound,
      } when fields.every((field) => (entry[field] as String).trim().isEmpty)) {
        fitText(sound, (value) {
          if (value.isEmpty) {
            fitted.remove('audio_cues');
          } else {
            fitted['audio_cues'] = {'sound': value};
          }
        });
      }
      return fitted;
    }

    final anchor = requiredUser.isEmpty
        ? null
        : fitEntry(requiredUser, remaining);
    if (anchor != null) remaining -= countTokens(jsonEncode(anchor)) + 1;
    for (final entry in history.reversed) {
      if (identical(entry, requiredUser)) {
        kept.add(anchor!);
        continue;
      }
      final cost = countTokens(jsonEncode(entry)) + 1;
      if (cost > remaining) {
        final partial = fitEntry(entry, remaining);
        if ((partial['text'] as String).isNotEmpty ||
            partial['audio_transcript']?.toString().isNotEmpty == true ||
            partial['audio_cues'] != null) {
          kept.add(partial);
        }
        break;
      }
      kept.add(entry);
      remaining -= cost;
    }
    if (anchor != null && !kept.contains(anchor)) kept.add(anchor);
    return encode(kept.reversed);
  }

  ({String text, GroupMember? next, List<GroupMember> nextSpeakers}) parse(
    String reply,
  ) {
    final value = jsonDecode(reply);
    if (value is! Map || value['message'] is! String) {
      throw const FormatException('机器人未返回有效群聊消息');
    }
    var text = sanitizeAssistantSegments([
      value['message'] as String,
    ]).join('\n').trim();
    text = String.fromCharCodes(text.runes.take(2400));
    final options = candidates;
    final slot = value['next'];
    final slots = <int>{
      if (slot is int) slot,
      if (slot is List && slot.every((entry) => entry is int))
        ...slot.cast<int>(),
    };
    final next = [
      if (text.isNotEmpty && !isGroupConversationEnding(text))
        for (final slot in slots)
          if (slot > 0 && slot <= options.length) options[slot - 1],
    ];
    return (text: text, next: next.firstOrNull, nextSpeakers: next);
  }
}

/// Only recognize clear standalone endings, not quoted dialogue or a mention
/// of a pause inside an otherwise normal message.
bool isGroupConversationEnding(String text) =>
    isGroupStopRequest(text) ||
    RegExp(
      r'^(?:那(?:我|我们)?(?:就)?|我(?:先|就)?|我们(?:就)?)?(?:不聊了|不聊啦|先不聊了|先聊到这(?:里|儿)?|聊到这(?:里|儿)?吧|到此为止吧|今天就聊到这(?:里|儿)?吧)[。！!～~，,\s]*$',
    ).hasMatch(text.trim());

class GroupRoundOutcome {
  const GroupRoundOutcome({this.next = const [], this.stop = false});

  final List<GroupMember> next;
  final bool stop;
}

/// Only advance after every member has settled and delivery has completed.
/// Outcomes are delivered in route order, even when requests finish out of order.
Future<void> runGroupRounds<T>({
  required List<GroupMember> first,
  required bool Function() isCancelled,
  required Future<List<Future<T> Function()>> Function(List<GroupMember>)
  prepare,
  required Future<GroupRoundOutcome> Function(GroupMember, T) deliver,
  required void Function(GroupMember, Object) onError,
  Future<bool> Function()? allowHandoff,
}) async {
  var round = first;
  while (round.isNotEmpty && !isCancelled()) {
    final requests = await prepare(round);
    if (isCancelled()) return;
    final settled = await Future.wait([
      for (final run in requests)
        () async {
          try {
            return (value: await run(), error: null);
          } catch (error) {
            return (value: null, error: error);
          }
        }(),
    ]);
    final next = <String, GroupMember>{};
    var stop = false;
    for (final (i, member) in round.indexed) {
      if (isCancelled()) return;
      final result = settled[i];
      try {
        if (result.error case final error?) {
          onError(member, error);
          continue;
        }
        final outcome = await deliver(member, result.value as T);
        stop |= outcome.stop;
        for (final target in outcome.next) {
          next[target.id] = target;
        }
      } catch (error) {
        if (!isCancelled()) onError(member, error);
      }
    }
    if (stop || next.isEmpty || isCancelled()) return;
    if (allowHandoff != null && !await allowHandoff()) return;
    round = next.values.toList();
  }
}
