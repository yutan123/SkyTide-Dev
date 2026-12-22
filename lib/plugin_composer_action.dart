import 'plugin_message_action.dart';

/// The two manifest lists have independent IDs and handlers.
enum PluginComposerSurface {
  privateChat('chatComposerActions', 'chat.composerActions', 'private'),
  groupChat('groupComposerActions', 'group.composerActions', 'group');

  const PluginComposerSurface(this.field, this.capability, this.kind);
  final String field, capability, kind;
}

typedef PluginComposerTarget = ({String? botId, int? groupId});

final class PluginComposerAction {
  const PluginComposerAction(this.id, this.label, this.icon);
  final String id, label;
  final String? icon;

  static List<PluginComposerAction> parse(
    Object? value,
    PluginComposerSurface surface, {
    bool Function(String)? hasFile,
  }) {
    if (value == null) return const [];
    if (value is! List || value.length > 16) {
      throw FormatException('${surface.field} 最多声明 16 项');
    }
    final ids = <String>{};
    return [for (final item in value) _parse(item, ids, surface, hasFile)];
  }

  static PluginComposerAction _parse(
    Object? item,
    Set<String> ids,
    PluginComposerSurface surface,
    bool Function(String)? hasFile,
  ) {
    if (item is Map &&
        item.keys.every((key) => const {'id', 'label', 'icon'}.contains(key)) &&
        PluginMessageAction.validId(item['id']) &&
        PluginMessageAction.validLabel(item['label']) &&
        ids.add(item['id'] as String)) {
      final icon = item['icon'];
      if (!item.containsKey('icon') ||
          (icon is String &&
              RegExp(
                r'\.(png|jpe?g|webp|gif)$',
                caseSensitive: false,
              ).hasMatch(icon) &&
              icon
                  .split('/')
                  .every(
                    (part) => part.isNotEmpty && part != '.' && part != '..',
                  ) &&
              !icon.contains(RegExp(r'[:\\\x00]')) &&
              (hasFile == null || hasFile(icon)))) {
        return PluginComposerAction(
          item['id'] as String,
          item['label'] as String,
          icon as String?,
        );
      }
    }
    throw FormatException('${surface.field} 的 id、label 或 icon 无效，或 id 重复');
  }
}
