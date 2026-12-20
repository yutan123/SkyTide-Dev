import 'assistant_markup.dart';

const _styleLabels = {'说话方式', '说话风格', '表达风格', '表达习惯', '语言风格', '语气习惯', '口癖'};

/// Only explicitly labeled style instructions, not general rules or memories.
List<String> groupStyleInstructions(Iterable<Map<String, Object?>> rows) {
  final instructions = <String>{};
  for (final row in rows) {
    final category = row['category']?.toString().trim();
    final title = row['title']?.toString().trim();
    if (!_styleLabels.contains(category) &&
        !(category == '规则' && _styleLabels.contains(title)))
      continue;
    final content = row['content']?.toString().trim() ?? '';
    if (content.isNotEmpty)
      instructions.add(String.fromCharCodes(content.runes.take(420)));
    if (instructions.length == 4) break;
  }
  return instructions.toList();
}

/// Infer presentation habits locally. No private message text, names,
/// quotations, user replies or factual details go into the model request.
String groupPrivateStyleHints(Iterable<Map<String, Object?>> rows) {
  final samples = <String>[];
  for (final row in rows) {
    final raw = row['content'];
    if (raw is! String || raw.trim().isEmpty) continue;
    final text = sanitizeAssistantSegments([raw]).join('\n').trim();
    if (text.isNotEmpty) samples.add(text);
    if (samples.length == 30) break;
  }
  if (samples.length < 3) return '';
  final lengths = samples.map((s) => s.runes.length).toList()..sort();
  final median = lengths[lengths.length ~/ 2];
  final lengthsHint = median <= 20
      ? '通常用短句'
      : median <= 65
      ? '通常简短说几句'
      : '习惯用相对完整的表达';
  bool often(bool Function(String) predicate) =>
      samples.where(predicate).length * 3 >= samples.length;
  bool rare(bool Function(String) predicate) =>
      samples.where(predicate).length * 5 <= samples.length;
  final emoji = RegExp(r'[\u{1F300}-\u{1FAFF}]', unicode: true);
  final modal = RegExp(r'[啊呀啦嘛呢呗哦诶哎][。！？!?~～\s]*$');
  final endsWithPunctuation = RegExp(r'[。！？!?…~～.]$');
  final openings = <String>[
    for (final word in [
      '嗯哼',
      '好嘛',
      '行吧',
      '啊这',
      '哦豁',
      '嘿嘿',
      '哈哈',
      '好耶',
      '可恶',
      '唔',
      '啧',
    ])
      if (samples.where((s) => s.startsWith(word)).length >= 3) word,
  ];
  return [
    lengthsHint,
    if (often((s) => s.contains('\n'))) '常分行说话',
    if (often(modal.hasMatch)) '句尾常有口语语气词',
    if (often((s) => s.contains('～') || s.contains('~'))) '常用波浪号带出语气',
    if (rare(endsWithPunctuation.hasMatch)) '句末经常不加标点',
    if (often(emoji.hasMatch)) '习惯偶尔用表情符号',
    if (rare(emoji.hasMatch)) '很少用表情符号',
    if (openings.isNotEmpty) '开口时偶尔会用「${openings.take(3).join('、')}」一类口头禅',
  ].join('；');
}
