import 'tide_glass_island.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_permissions.dart';
import 'db.dart';
import 'group_chat_store.dart';
import 'theme.dart';
import 'tide_appearance_surface.dart';

class ChatBackgroundPage extends StatefulWidget {
  const ChatBackgroundPage({super.key, this.groupId});

  final int? groupId;

  @override
  State<ChatBackgroundPage> createState() => _ChatBackgroundPageState();
}

class _ChatBackgroundPageState extends State<ChatBackgroundPage> {
  List<Map<String, dynamic>> _bots = const [];
  Map<String, GroupChat> _groups = {};
  final Set<String> _selected = <String>{};
  Map<String, String> _backgrounds = <String, String>{};
  bool _loading = true;
  bool _saving = false;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final groupId = widget.groupId;
      final bots = groupId == null
          ? await DBManager().queryBots()
          : <Map<String, dynamic>>[];
      final groupStore = GroupChatStore.instance;
      final groups = groupId == null
          ? await groupStore.groups()
          : [if (await groupStore.get(groupId) case final group?) group];
      final groupRows = {for (final group in groups) group.scopedId: group};
      final prefs = await SharedPreferences.getInstance();
      final backgrounds = <String, String>{};
      for (final bot in bots) {
        final id = bot['id']?.toString() ?? '';
        final path = prefs.getString('chat_bg_$id') ?? '';
        if (id.isNotEmpty && path.isNotEmpty && await File(path).exists()) {
          backgrounds[id] = path;
        }
      }
      for (final group in groups) {
        final path = group.background;
        if (path != null && path.isNotEmpty && await File(path).exists()) {
          backgrounds[group.scopedId] = path;
        }
      }
      if (!mounted) return;
      setState(() {
        _groups = groupRows;
        _bots = [
          ...bots,
          for (final group in groups)
            {'id': group.scopedId, 'name': group.name},
        ];
        if (groupId != null && groupRows.isNotEmpty)
          _selected.add(groupRows.keys.single);
        _backgrounds = backgrounds;
      });
    } catch (_) {
      if (mounted) setState(() => _loadError = '聊天背景读取失败，请重试');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save(Future<void> Function() action) async {
    if (_saving || _loading || _loadError != null) return;
    setState(() => _saving = true);
    try {
      await action();
    } catch (_) {
      _notice('聊天背景保存失败，请重试');
      await _load();
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _deleteIfUnused(String path, SharedPreferences prefs) async {
    if (!path.replaceAll('\\', '/').contains('/chat_backgrounds/')) return;
    if (prefs.getKeys().any(
      (key) => key.startsWith('chat_bg_') && prefs.getString(key) == path,
    ))
      return;
    if ((await GroupChatStore.instance.groups()).any(
      (group) => group.background == path,
    ))
      return;
    final file = File(path);
    if (await file.exists()) await file.delete();
  }

  Future<void> _setBackground(
    SharedPreferences prefs,
    String id,
    String? path,
  ) async {
    final group = _groups[id];
    if (group != null) {
      await GroupChatStore.instance.setBackground(group.id, path);
    } else if (!await prefs.setString('chat_bg_$id', path ?? '')) {
      throw StateError('背景保存失败');
    }
  }

  Future<void> _pickForSelected() async {
    if (_selected.isEmpty) {
      _notice('请先选择聊天');
      return;
    }
    if (!await AppPermissions.photos(context, feature: '设置聊天背景图')) return;
    final image = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      maxWidth: 1800,
      imageQuality: 90,
    );
    if (image == null) return;
    final documents = await getApplicationDocumentsDirectory();
    final directory = Directory('${documents.path}/chat_backgrounds');
    await directory.create(recursive: true);
    final extension = image.path.split('.').last.toLowerCase();
    final file = File(
      '${directory.path}/background_${DateTime.now().millisecondsSinceEpoch}.$extension',
    );
    await File(image.path).copy(file.path);
    final prefs = await SharedPreferences.getInstance();
    for (final id in _selected) {
      final old = _backgrounds[id];
      await _setBackground(prefs, id, file.path);
      if (old != null && old != file.path) {
        await _deleteIfUnused(old, prefs);
      }
    }
    if (!mounted) return;
    setState(() {
      for (final id in _selected) {
        _backgrounds[id] = file.path;
      }
    });
    _notice('已应用到 ${_selected.length} 个聊天');
  }

  Future<void> _clearSelected() async {
    if (_selected.isEmpty) {
      _notice('请先选择聊天');
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    for (final id in _selected) {
      final old = _backgrounds[id];
      await _setBackground(prefs, id, null);
      if (old != null) await _deleteIfUnused(old, prefs);
    }
    if (!mounted) return;
    setState(() {
      for (final id in _selected) {
        _backgrounds.remove(id);
      }
    });
    _notice('已清除所选聊天的自定义背景');
  }

  void _notice(String text) {
    if (mounted)
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) =>
      TideBackground(child: _buildContent(context));

  Widget _buildContent(BuildContext context) {
    final theme = TideTheme.of(context);
    return TideIslandScaffold(
      header: tidePageHeader(context, title: '聊天背景图'),
      body: (topInset) => _loading
          ? Center(child: CircularProgressIndicator(color: theme.primary))
          : _loadError != null
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _loadError!,
                    style: TextStyle(color: theme.onBackgroundWeak),
                  ),
                  const SizedBox(height: 12),
                  TextButton.icon(
                    style: TextButton.styleFrom(foregroundColor: theme.primary),
                    onPressed: _load,
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('重试'),
                  ),
                ],
              ),
            )
          : _bots.isEmpty
          ? Center(
              child: Text(
                '暂无聊天',
                style: TextStyle(color: theme.onBackgroundWeak),
              ),
            )
          : ListView.builder(
              padding: EdgeInsets.fromLTRB(16, topInset + 12, 16, 120),
              itemCount: _bots.length + 1,
              itemBuilder: (context, index) {
                if (index == 0) {
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Row(
                      children: [
                        Text(
                          '选择聊天',
                          style: TextStyle(
                            color: theme.onBackgroundWeak,
                            fontFamily: 'TideFont',
                          ),
                        ),
                        const Spacer(),
                        Text(
                          '${_selected.length} 个已选',
                          style: TextStyle(
                            color: theme.onBackgroundFaint,
                            fontFamily: 'TideFont',
                          ),
                        ),
                      ],
                    ),
                  );
                }
                final bot = _bots[index - 1];
                final id = bot['id']?.toString() ?? '';
                final selected = _selected.contains(id);
                final path = _backgrounds[id];
                return TideMaterialCard(
                  target: 'card.bot',
                  color: theme.surface,
                  child: CheckboxListTile(
                    activeColor: theme.primary,
                    checkColor: Colors.white,
                    value: selected,
                    onChanged: _saving || widget.groupId != null
                        ? null
                        : (_) => setState(
                            () => selected
                                ? _selected.remove(id)
                                : _selected.add(id),
                          ),
                    secondary: path == null
                        ? CircleAvatar(
                            child: Text(
                              (bot['name']?.toString() ?? '机').characters.first,
                            ),
                          )
                        : ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Image.file(
                              File(path),
                              width: 48,
                              height: 48,
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) => Icon(
                                Icons.broken_image_outlined,
                                color: theme.onGlassWeak,
                              ),
                            ),
                          ),
                    title: Row(
                      children: [
                        Expanded(
                          child: Text(
                            bot['name']?.toString() ?? '未命名机器人',
                            style: const TextStyle(fontFamily: 'TideFont'),
                          ),
                        ),
                        if (path != null)
                          Icon(
                            Icons.check_circle_rounded,
                            color: theme.primary,
                            size: 19,
                            semanticLabel: '已设置聊天背景',
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: theme.primary,
                  side: BorderSide(color: theme.primary),
                ),
                onPressed: _loading || _saving || _loadError != null
                    ? null
                    : () => _save(_clearSelected),
                icon: const Icon(Icons.delete_outline_rounded),
                label: Text(widget.groupId == null ? '清除' : '恢复全局'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: theme.primary,
                  foregroundColor: Colors.white,
                ),
                onPressed: _loading || _saving || _loadError != null
                    ? null
                    : () => _save(_pickForSelected),
                icon: const Icon(Icons.wallpaper_rounded),
                label: const Text('选择图片'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
