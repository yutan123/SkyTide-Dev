import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'plugin_composer_action.dart';
import 'plugin_service.dart';
import 'tide_glass_island.dart';
import 'theme.dart';
import 'wallpaper_readability.dart';

/// Stays above, rather than inside, the conversation input surface.
class ChatPluginToolbar extends StatefulWidget {
  const ChatPluginToolbar({
    super.key,
    required this.target,
    this.leading,
    this.trailing,
    this.showPlugins = true,
    this.groupMemberIds,
    this.service,
  });

  final PluginComposerTarget target;
  final Widget? leading, trailing;
  final bool showPlugins;
  final List<String>? groupMemberIds;
  final PluginService? service;

  @override
  State<ChatPluginToolbar> createState() => _ChatPluginToolbarState();
}

class _ChatPluginToolbarState extends State<ChatPluginToolbar> {
  PluginService get _service => widget.service ?? PluginService.instance;
  Future<List<PluginComposerButton>>? _buttons;

  void _refresh() {
    if (!mounted || !widget.showPlugins) return;
    setState(() => _load());
  }

  void _load({bool initializeRuntime = false}) {
    _buttons = widget.showPlugins
        ? _service.composerActions(
            widget.target,
            initializeRuntime: initializeRuntime,
          )
        : null;
  }

  @override
  void initState() {
    super.initState();
    _service.composerRevision.addListener(_refresh);
    _load(initializeRuntime: true);
  }

  @override
  void didUpdateWidget(covariant ChatPluginToolbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.service != oldWidget.service) {
      (oldWidget.service ?? PluginService.instance).composerRevision
          .removeListener(_refresh);
      _service.composerRevision.addListener(_refresh);
      _load(initializeRuntime: true);
      return;
    }
    if (widget.target != oldWidget.target ||
        widget.showPlugins != oldWidget.showPlugins ||
        !listEquals(widget.groupMemberIds, oldWidget.groupMemberIds)) {
      _load(initializeRuntime: !oldWidget.showPlugins);
    }
  }

  @override
  void dispose() {
    _service.composerRevision.removeListener(_refresh);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<PluginComposerButton>>(
      key: ValueKey((widget.target, _service)),
      future: _buttons,
      builder: (context, snapshot) {
        final buttons = widget.showPlugins
            ? snapshot.data ?? const <PluginComposerButton>[]
            : const <PluginComposerButton>[];
        if (buttons.isEmpty &&
            widget.leading == null &&
            widget.trailing == null) {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 4),
          child: Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  primary: false,
                  child: Row(
                    children: [
                      if (widget.leading case final leading?) leading,
                      for (final button in buttons)
                        Padding(
                          key: ValueKey((button.pack, button.action.id)),
                          padding: EdgeInsets.only(
                            left:
                                widget.leading != null ||
                                    button != buttons.first
                                ? 6
                                : 0,
                          ),
                          child: _PluginToolbarChip(
                            key: ValueKey(button.action.id),
                            button: button,
                            run: () => _service.runComposerAction(
                              button,
                              widget.target,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (widget.trailing case final trailing?)
                Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: trailing,
                ),
            ],
          ),
        );
      },
    );
  }
}

class _PluginToolbarChip extends StatefulWidget {
  const _PluginToolbarChip({
    super.key,
    required this.button,
    required this.run,
  });

  final PluginComposerButton button;
  final Future<String?> Function() run;

  @override
  State<_PluginToolbarChip> createState() => _PluginToolbarChipState();
}

class _PluginToolbarChipState extends State<_PluginToolbarChip> {
  bool _busy = false;

  Future<void> _tap() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final result = await widget.run();
      if (result != null && result.trim().isNotEmpty && mounted) {
        _show(result);
      }
    } catch (_) {
      if (mounted) _show('插件操作未完成');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _show(String text) {
    if (ModalRoute.of(context)?.isCurrent == false) return;
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = TideTheme.of(context);
    final pack = widget.button.pack;
    final label = widget.button.action.label;
    final fallback = Icon(Icons.power_rounded, size: 17, color: theme.primary);
    Widget image(String path, Widget error) => ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: Image.file(
        File(p.join(pack.directory.path, path)),
        width: 17,
        height: 17,
        fit: BoxFit.cover,
        cacheWidth: (17 * MediaQuery.devicePixelRatioOf(context)).ceil(),
        errorBuilder: (_, _, _) => error,
      ),
    );
    Widget icon = fallback;
    if (pack.manifest['icon'] case final String path) icon = image(path, icon);
    if (widget.button.action.icon case final path?) icon = image(path, icon);
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: TideGlassIsland(
        compact: true,
        accent: theme.primary,
        onPressed: _busy ? null : _tap,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_busy)
              SizedBox.square(
                dimension: 17,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: theme.primary,
                ),
              )
            else
              icon,
            const SizedBox(width: 5),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 180),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: wallpaperForeground(
                    theme.primary,
                    Color.alphaBlend(
                      theme.primary.withValues(alpha: .12),
                      theme.surface,
                    ),
                  ),
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
