import 'dart:convert';

enum ChatMemoryScope { older, all }

class ChatMemorySettings {
  const ChatMemorySettings({
    this.keep = 15,
    this.trigger = 35,
    this.force = 50,
    this.scope = ChatMemoryScope.older,
  });

  static const key = 'chat_memory_settings_v1';
  static const idleTime = Duration(minutes: 5);
  static const dailyHour = 12;
  final int keep, trigger, force;
  final ChatMemoryScope scope;

  bool get isValid => keep > 0 && keep < trigger && trigger < force;

  factory ChatMemorySettings.decode(String? raw) {
    try {
      final data = jsonDecode(raw ?? '') as Map;
      final settings = ChatMemorySettings(
        keep: data['keep'] as int,
        trigger: data['trigger'] as int,
        force: data['force'] as int,
        scope: data['scope'] == 'all'
            ? ChatMemoryScope.all
            : ChatMemoryScope.older,
      );
      if (settings.isValid) return settings;
    } on FormatException {
      // Older installations do not have this setting.
    } on TypeError {
      // Reject partial or invalid settings as a unit.
    }
    return const ChatMemorySettings();
  }

  String encode() => jsonEncode({
    'keep': keep,
    'trigger': trigger,
    'force': force,
    'scope': scope.name,
  });
}

bool chatMemoryFarewell(String text) {
  final input = text.toLowerCase();
  return const ['再见', '拜拜', '晚安', '早点休息', '886'].any(input.contains) ||
      RegExp(r'\b(?:bye|goodbye)\b').hasMatch(input);
}

DateTime nextChatMemoryNoon(
  DateTime now,
  int thresholdReachedAt,
  int lastDailyAt,
) {
  final today = DateTime(
    now.year,
    now.month,
    now.day,
    ChatMemorySettings.dailyHour,
  );
  if (thresholdReachedAt <= today.millisecondsSinceEpoch &&
      lastDailyAt < today.millisecondsSinceEpoch) {
    return today;
  }
  return DateTime(
    now.year,
    now.month,
    now.day + 1,
    ChatMemorySettings.dailyHour,
  );
}
