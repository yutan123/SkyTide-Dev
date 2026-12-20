import 'dart:convert';

import 'assistant_markup.dart';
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
  });

  final int? id;
  final GroupAttachment? attachment;
  final List<Map<String, String>> sources;
  final String? senderId;
  final String senderName, text;
  final int time;
  final List<GroupMention> mentions;
  bool get isUser => senderId == null;
}

class GroupAttachment {
  const GroupAttachment(this.kind, this.path, this.name);

  static const kinds = {'image', 'sticker', 'video', 'file'};
  final String kind, path, name;

  Map<String, String> toJson() => {'kind': kind, 'path': path, 'name': name};

  static GroupAttachment? decode(Object? value) {
    if (value is! Map) return null;
    final kind = value['kind'], path = value['path'], name = value['name'];
    if (!kinds.contains(kind) ||
        path is! String ||
        path.isEmpty ||
        name is! String ||
        name.isEmpty)
      return null;
    return GroupAttachment(kind as String, path, name);
  }
}

int groupContextBudget(Map<String, dynamic> bot) =>
    (bot['max_tokens'] as int? ?? 10000).clamp(1000, 128000);

bool isGroupStopRequest(String text) => RegExp(
  r'^(?:(?:请)?(?:大家|你们|所有人|全群)(?:都)?[，,\s]*)?(?:请)?(?:先)?(?:别说了|不要说了|别聊了|不要聊了|停止聊天|安静(?:一下)?|暂停(?:一下)?|都闭嘴)[。！!，,\s]*$',
).hasMatch(text.trim());

// One serial chain. The request cap is only a safety net, not a turn rule.
class GroupTurn {
  static const safetyRequestLimit = 24;
  static const safetyTokenLimit = 160000;
  static const safetyDuration = Duration(minutes: 3);
  static const outputReserve = 512;

  GroupTurn(List<GroupMember> members, {required int budget})
    : members = List.unmodifiable(members),
      budget = budget.clamp(1, safetyRequestLimit);

  final List<GroupMember> members;
  final int budget;
  int _requests = 0;
  GroupMember? _current;
  final _recentReplies = <String>[];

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
    if (_requests >= budget ||
        !members.any((member) => member.id == speaker.id) ||
        _current?.id == speaker.id) {
      throw StateError('该轮发言者不在群内、试图交接给自己或超过安全预算');
    }
    _requests++;
    _current = speaker;
  }

  List<GroupMember> get candidates => _requests >= budget
      ? const []
      : members.where((m) => m.id != _current?.id).toList();

  String input({
    required GroupMember speaker,
    required String groupName,
    required List<GroupMessage> history,
    required bool voice,
    required bool initial,
    bool addressed = false,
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
          ? '主动开启群聊话题'
          : '接续当前上下文',
      'history': [
        for (final message in history)
          historyEntry(message, replyToThis: identical(message, replyTo)),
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
  }) => {
    'id': message.senderId,
    'name': message.isUser ? '用户' : message.senderName,
    'text': message.text,
    if (message.attachment case final attachment?)
      'attachment': {
        'kind': attachment.kind,
        'name': attachment.name,
        if (message.id case final id?)
          'reference': attachment.kind == 'video' ? 'VID-group_$id' : id,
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
      final runes = (entry['text'] as String).runes.toList();
      var low = 0;
      var high = runes.length;
      while (low < high) {
        final mid = (low + high + 1) ~/ 2;
        final candidate = {
          ...entry,
          'text': String.fromCharCodes(runes.take(mid)),
        };
        if (countTokens(jsonEncode(candidate)) + 1 <= limit) {
          low = mid;
        } else {
          high = mid - 1;
        }
      }
      return {...entry, 'text': String.fromCharCodes(runes.take(low))};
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
        if ((partial['text'] as String).isNotEmpty) kept.add(partial);
        break;
      }
      kept.add(entry);
      remaining -= cost;
    }
    if (anchor != null && !kept.contains(anchor)) kept.add(anchor);
    return encode(kept.reversed);
  }

  ({String text, GroupMember? next}) parse(String reply) {
    final value = jsonDecode(reply);
    if (value is! Map || value['message'] is! String) {
      throw const FormatException('机器人未返回有效群聊消息');
    }
    var text = sanitizeAssistantSegments([
      value['message'] as String,
    ]).join('\n').trim();
    text = String.fromCharCodes(text.runes.take(2400));
    final normalized = text.toLowerCase().replaceAll(
      RegExp(r'[\s，。！？、,.!?]'),
      '',
    );
    if (normalized.isEmpty || _recentReplies.contains(normalized)) {
      return (text: '', next: null);
    }
    _recentReplies.add(normalized);
    if (_recentReplies.length > 8) _recentReplies.removeAt(0);
    final slot = value['next'];
    final options = candidates;
    return (
      text: text,
      next: text.isNotEmpty && slot is int && slot > 0 && slot <= options.length
          ? options[slot - 1]
          : null,
    );
  }
}
