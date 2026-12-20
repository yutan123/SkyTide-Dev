import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import 'ai.dart';
import 'app_permissions.dart';
import 'bot_avatar_crop_page.dart';
import 'bot_state.dart';
import 'db.dart';
import 'chat_video.dart';
import 'data_transfer.dart';
import 'plugin_service.dart';
import 'global_notice.dart';
import 'group_chat.dart';
import 'group_chat_store.dart';
import 'group_mentions.dart';
import 'theme.dart';
import 'tide_appearance_surface.dart';
import 'tide_button_feedback.dart';
import 'tide_glass_island.dart';
import 'ui_components.dart';

part 'ui_group_chat_room.dart';

final _store = GroupChatStore.instance;

void _notice(String text) => GlobalNotice.show(text);
MaterialPageRoute<T> _route<T>(Widget child) =>
    MaterialPageRoute(builder: (_) => child);

Widget _action(
  BuildContext context,
  IconData icon,
  String label,
  VoidCallback? tap,
) => TideGlassIsland(
  circular: true,
  tooltip: label,
  onPressed: tap,
  child: Icon(icon, color: TideTheme.of(context).onBackgroundStrong),
);

Widget _page(
  BuildContext context,
  String title,
  Widget Function(double) body, {
  Widget? trailing,
  Widget? floating,
  String? subtitle,
}) => TideBackground(
  child: TideIslandScaffold(
    header: TideGlassIslandHeader(
      title: title,
      subtitle: subtitle,
      onBack: () => Navigator.pop(context),
      trailing: trailing,
      pinTrailing: true,
    ),
    body: body,
    floatingActionButton: floating,
  ),
);

Future<Map<String, Map<String, dynamic>>> _botRows() async => {
  for (final row in await DBManager().getAllBots(throwOnError: true))
    row['id'] as String: row,
};

class GroupChatListSection extends StatefulWidget {
  const GroupChatListSection({super.key});

  @override
  State<GroupChatListSection> createState() => _GroupChatListSectionState();
}

class _GroupChatListSectionState extends State<GroupChatListSection> {
  late Future<List<GroupChat>> _groups = _store.groups();
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    GroupChatStore.revision.addListener(_load);
  }

  void _load() => setState(() => _groups = _store.groups());

  @override
  void dispose() {
    GroupChatStore.revision.removeListener(_load);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<GroupChat>>(
    future: _groups,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return TextButton(onPressed: _load, child: const Text('重新加载群聊'));
      }
      return Column(
        children: [
          for (final group in snapshot.data ?? const <GroupChat>[])
            TideMaterialCard(
              child: TideTapGesture(
                onTap: () async {
                  if (_opening) return;
                  _opening = true;
                  try {
                    await Navigator.push(
                      context,
                      _route(GroupChatPage(group: group)),
                    );
                  } finally {
                    _opening = false;
                  }
                },
                child: ListTile(
                  leading: SkyTideAvatar(
                    name: group.name,
                    path: group.avatar,
                    size: 42,
                  ),
                  title: Text(
                    group.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text('群聊 · ${group.memberIds.length} 位机器人'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                ),
              ),
            ),
        ],
      );
    },
  );
}

class GroupMemberPicker extends StatefulWidget {
  const GroupMemberPicker({super.key, this.initial});
  final List<String>? initial;

  @override
  State<GroupMemberPicker> createState() => _GroupMemberPickerState();
}

class _GroupMemberPickerState extends State<GroupMemberPicker> {
  late final _selected = {...?widget.initial};
  late Future<Map<String, Map<String, dynamic>>> _bots = _botRows();
  bool _saving = false;

  Future<void> _next(List<GroupMember> available) async {
    final chosen = [
      for (final id in _selected)
        for (final member in available)
          if (member.id == id) member,
    ];
    if (_saving || chosen.isEmpty) return;
    if (widget.initial != null) {
      Navigator.pop(context, chosen.map((m) => m.id).toList());
      return;
    }
    setState(() => _saving = true);
    try {
      final group = await _store.create(chosen);
      if (mounted)
        Navigator.pushReplacement(context, _route(GroupChatPage(group: group)));
    } catch (_) {
      if (mounted) _notice('新建群聊失败，请重试');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _bots,
    builder: (context, snapshot) {
      final members = [
        for (final row
            in snapshot.data?.values ?? const <Map<String, dynamic>>[])
          if (!isBotDisabled(row['is_disabled'])) GroupMember.fromBot(row),
      ];
      final count = members.where((m) => _selected.contains(m.id)).length;
      return _page(
        context,
        '选择机器人',
        (inset) => !snapshot.hasData
            ? Center(
                child: snapshot.hasError
                    ? TextButton(
                        onPressed: () => setState(() => _bots = _botRows()),
                        child: const Text('重新加载'),
                      )
                    : const CircularProgressIndicator(),
              )
            : members.isEmpty
            ? const Center(child: Text('还没有可加入群聊的机器人'))
            : ListView(
                padding: EdgeInsets.fromLTRB(16, inset + 8, 16, 88),
                children: [
                  for (final member in members)
                    TideMaterialCard(
                      child: CheckboxListTile(
                        secondary: SkyTideAvatar(
                          name: member.name,
                          path: member.avatar,
                          size: 42,
                        ),
                        title: Text(member.name),
                        value: _selected.contains(member.id),
                        onChanged: _saving
                            ? null
                            : (checked) => setState(() {
                                if (checked == true) {
                                  _selected.add(member.id);
                                } else {
                                  _selected.remove(member.id);
                                }
                              }),
                      ),
                    ),
                ],
              ),
        subtitle: '至少选择一位',
        floating: count == 0
            ? null
            : TideGlassIsland(
                accent: TideTheme.of(context).primary,
                onPressed: _saving ? null : () => _next(members),
                child: Text(_saving ? '创建中…' : '继续 · $count'),
              ),
      );
    },
  );
}

class _GroupSettingsPage extends StatefulWidget {
  const _GroupSettingsPage({required this.group});
  final GroupChat group;

  @override
  State<_GroupSettingsPage> createState() => _GroupSettingsPageState();
}

class _GroupSettingsPageState extends State<_GroupSettingsPage> {
  late final _name = TextEditingController(text: widget.group.name);
  late String _avatar = widget.group.avatar;
  late List<String> _ids = widget.group.memberIds;
  late bool _handoff = widget.group.handoff;
  bool _working = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      _notice('请填写群聊名字');
      return;
    }
    setState(() => _working = true);
    try {
      await _store.update(
        GroupChat(
          id: widget.group.id,
          name: name,
          memberIds: _ids,
          avatar: _avatar,
          handoff: _handoff,
        ),
      );
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) _notice('群聊设置保存失败');
    } finally {
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        setState(() => _working = false);
      }
    }
  }

  Future<void> _pickAvatar() async {
    setState(() => _working = true);
    try {
      final image = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: 1024,
      );
      if (!mounted || image == null) return;
      final result = await selectBotAvatarCrop(context, image.path);
      if (mounted && result != null) setState(() => _avatar = result);
    } catch (_) {
      if (mounted) _notice('无法打开这张图片');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _clear() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除聊天记录？'),
        content: const Text('只删除这个群的消息，不影响成员、群设置和私聊。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    setState(() => _working = true);
    try {
      await _store.clear(widget.group.id);
      if (mounted) _notice('已删除群聊记录');
    } catch (_) {
      if (mounted) _notice('删除失败，请重试');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) => _page(
    context,
    '群聊设置',
    (inset) => ListView(
      padding: EdgeInsets.fromLTRB(16, inset + 12, 16, 24),
      children: [
        TideMaterialCard(
          child: ListTile(
            onTap: _working ? null : _pickAvatar,
            leading: SkyTideAvatar(name: _name.text, path: _avatar, size: 42),
            title: const Text('群聊头像'),
            trailing: const Icon(Icons.chevron_right_rounded),
          ),
        ),
        TideMaterialCard(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
            child: TextField(
              controller: _name,
              maxLength: 32,
              enabled: !_working,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: '群聊名字',
                border: InputBorder.none,
                counterText: '',
              ),
            ),
          ),
        ),
        TideMaterialCard(
          child: ListTile(
            title: const Text('群聊成员'),
            subtitle: Text('${_ids.length} 位机器人'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: _working
                ? null
                : () async {
                    final ids = await Navigator.push(
                      context,
                      _route<List<String>>(GroupMemberPicker(initial: _ids)),
                    );
                    if (mounted && ids != null) setState(() => _ids = ids);
                  },
          ),
        ),
        TideMaterialCard(
          child: SwitchListTile(
            title: const Text('允许机器人接话'),
            subtitle: const Text('机器人可以把话交给下一位；没人需要接话时就停下。'),
            value: _handoff,
            onChanged: _working
                ? null
                : (value) => setState(() => _handoff = value),
          ),
        ),
        const SizedBox(height: 12),
        TideMaterialCard(
          child: ListTile(
            title: Text(
              '删除聊天记录',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
            leading: const Icon(Icons.delete_outline_rounded),
            onTap: _working ? null : _clear,
          ),
        ),
      ],
    ),
    trailing: TideGlassIsland(
      onPressed: _working ? null : _save,
      accent: TideTheme.of(context).primary,
      child: const Text('保存'),
    ),
  );
}
