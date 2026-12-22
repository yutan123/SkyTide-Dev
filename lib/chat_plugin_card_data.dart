import 'dart:convert';

import 'plugin_media_contract.dart';

String encodePluginMessageCard(Map<String, dynamic> args) {
  final size = args['size'] ?? 'regular';
  final icon = args['icon'] ?? 'note';
  final color = args['color'];
  if (!const {'compact', 'regular', 'wide'}.contains(size) ||
      !const {'note', 'task', 'calendar', 'star', 'info'}.contains(icon) ||
      (color != null &&
          (color is! String ||
              !RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(color)))) {
    throw const FormatException('卡片尺寸、图标或颜色无效');
  }
  return jsonEncode({
    'title': PluginMediaContract.text(
      args['title'],
      'title',
      100,
      required: true,
    ),
    'body': PluginMediaContract.text(args['body'], 'body', 2000),
    'prompt': PluginMediaContract.text(args['prompt'], 'prompt', 2000),
    'actionLabel': PluginMediaContract.text(
      args['actionLabel'],
      'actionLabel',
      40,
    ),
    'size': size,
    'icon': icon,
    'color': color,
  });
}
