import 'group_chat.dart';

class GroupMention {
  const GroupMention(this.start, this.end, this.memberId);

  final int start, end;
  final String memberId;

  List<Object> toJson() => [start, end, memberId];

  static List<GroupMention> decode(Object? value, String text) {
    if (value is! List) return const [];
    final result = <GroupMention>[];
    var lastEnd = 0;
    for (final row in value) {
      if (row is! List ||
          row.length != 3 ||
          row[0] is! int ||
          row[1] is! int ||
          row[2] is! String)
        continue;
      final start = row[0] as int;
      final end = row[1] as int;
      if (start < lastEnd ||
          end <= start + 1 ||
          end > text.length ||
          text[start] != '@')
        continue;
      result.add(GroupMention(start, end, row[2] as String));
      lastEnd = end;
    }
    return result;
  }
}

final _space = RegExp(r'\s');
final _asciiWord = RegExp(r'[A-Za-z0-9._%+\-@]');

List<GroupMember> resolveGroupMentionTargets(
  List<GroupMention> mentions,
  Iterable<GroupMember> members,
) {
  final byId = {for (final member in members) member.id: member};
  return mentions
      .map((mention) => mention.memberId)
      .toSet()
      .map((id) => byId[id])
      .nonNulls
      .toList();
}

bool _mentionStart(String text, int index) =>
    index == 0 || !_asciiWord.hasMatch(text[index - 1]);

class GroupMentionRoster {
  GroupMentionRoster(List<GroupMember> members) {
    final names = <String, List<GroupMember>>{};
    for (final member in members) {
      final name = member.name.trim().replaceAll(RegExp(r'\s+'), ' ');
      if (name.isNotEmpty) names.putIfAbsent(name, () => []).add(member);
    }
    for (final entry in names.entries) {
      if (entry.value.length == 1) {
        labels[entry.key] = entry.value.single;
        continue;
      }
      var n = 0;
      for (final member in entry.value) {
        String label;
        do {
          label = '${entry.key}（${++n}）';
        } while (names.containsKey(label) || labels.containsKey(label));
        labels[label] = member;
      }
    }
    _longestFirst = labels.keys.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
  }

  final labels = <String, GroupMember>{};
  late final List<String> _longestFirst;

  List<GroupMention> parse(String text) {
    final mentions = <GroupMention>[];
    for (var i = text.indexOf('@'); i != -1; i = text.indexOf('@', i + 1)) {
      if (!_mentionStart(text, i)) continue;
      for (final label in _longestFirst) {
        final end = i + 1 + label.length;
        if (!text.startsWith(label, i + 1) ||
            (end < text.length && !_space.hasMatch(text[end])))
          continue;
        mentions.add(GroupMention(i, end, labels[label]!.id));
        i = end - 1;
        break;
      }
    }
    return mentions;
  }

  ({int start, int end, List<String> labels})? suggestions(
    String text,
    int cursor,
  ) {
    if (cursor <= 0 || cursor > text.length) return null;
    final start = text.lastIndexOf('@', cursor - 1);
    if (start < 0 || !_mentionStart(text, start)) return null;
    final prefix = text.substring(start + 1, cursor).toLowerCase();
    final matches = labels.keys
        .where((label) => label.toLowerCase().startsWith(prefix))
        .toList();
    if (matches.isEmpty) return null;
    // When editing inside an existing mention, replace its suffix as well.
    final current = parse(text).where((m) => m.start == start).firstOrNull;
    final end = current != null && current.end > cursor ? current.end : cursor;
    return (start: start, end: end, labels: matches);
  }
}
