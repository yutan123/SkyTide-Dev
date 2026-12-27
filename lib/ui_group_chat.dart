import 'chat_header_color.dart';
import 'wechat_theme_widgets.dart';
import 'chat_shared_media.dart';
import 'chat_media_groups.dart';
import 'chat_media_stack.dart';
import 'chat_motion_photo.dart';
import 'chat_motion_photo_view.dart';
import 'wallpaper_readability.dart';
import 'telegram_theme_widgets.dart';
import 'telegram_attachment_sheet.dart';
import 'chat_room_wallpaper.dart';
import 'chat_background_page.dart';
import 'chat_room_header.dart';
import 'chat_room_components.dart';
import 'chat_emoji_panel.dart';
import 'chat_plugin_toolbar.dart';
import 'chat_message_content_widgets.dart';
import 'chat_look_widgets.dart';
import 'chat_look.dart';
import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import 'ai.dart';
import 'audio_recognition.dart';
import 'app_permissions.dart';
import 'android_selection_menu.dart';
import 'bot_avatar_crop_page.dart';
import 'bot_state.dart';
import 'db.dart';
import 'chat_video.dart';
import 'video_input.dart';
import 'global_notice.dart';
import 'group_chat.dart';
import 'group_chat_runner.dart';
import 'group_chat_store.dart';
import 'group_mentions.dart';
import 'group_proactive_service.dart';
import 'theme.dart';
import 'tide_appearance_surface.dart';
import 'tide_glass_island.dart';
import 'tide_settings_group.dart';
import 'ui_components.dart';
import 'conversation_list_card.dart';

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
  VoidCallback? onBack,
}) => TideBackground(
  child: TideIslandScaffold(
    header: TideGlassIslandHeader(
      title: title,
      subtitle: subtitle,
      onBack: onBack ?? () => Navigator.pop(context),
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

Future<bool> confirmGroupDissolution(
  BuildContext context,
  GroupChat group,
) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('解散群聊？'),
      content: Text('「${group.name}」和群聊记录将被删除，不影响机器人的私聊。'),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, true),
          style: TextButton.styleFrom(
            foregroundColor: Theme.of(context).colorScheme.error,
          ),
          child: const Text('解散'),
        ),
      ],
    ),
  );
  if (!context.mounted || confirmed != true) return false;
  try {
    await _store.dissolve(group.id);
  } catch (error) {
    debugPrint('[group_chat] dissolve failed: $error');
    if (context.mounted) _notice('解散失败，请重试');
    return false;
  }
  try {
    final docs = await getApplicationDocumentsDirectory();
    final media = Directory(
      p.join(docs.path, GroupChatStore.mediaDirectory, '${group.id}'),
    );
    if (await media.exists()) await media.delete(recursive: true);
  } catch (error) {
    debugPrint('[group_chat] dissolved group media cleanup failed: $error');
  }
  return true;
}

class GroupMemberPicker extends StatefulWidget {
  const GroupMemberPicker({super.key});

  @override
  State<GroupMemberPicker> createState() => _GroupMemberPickerState();
}

class _GroupMemberPickerState extends State<GroupMemberPicker> {
  final _selected = <String>{};
  late Future<Map<String, Map<String, dynamic>>> _bots = _botRows();
  bool _saving = false;

  Future<void> _next(List<GroupMember> available) async {
    final chosen = [
      for (final id in _selected)
        for (final member in available)
          if (member.id == id) member,
    ];
    if (_saving || chosen.isEmpty) return;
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
  late bool _proactive = widget.group.proactive.enabled;
  late final _minMinutes = TextEditingController(
    text: '${widget.group.proactive.minMinutes}',
  );
  late final _maxMinutes = TextEditingController(
    text: '${widget.group.proactive.maxMinutes}',
  );
  late final _rounds = TextEditingController(
    text: '${widget.group.maxHandoffRounds}',
  );
  final _nameFocus = FocusNode();
  final _roundsFocus = FocusNode();
  final _minFocus = FocusNode();
  final _maxFocus = FocusNode();
  late GroupProactivePolicy _lastRange = widget.group.proactive;
  String? _nameError, _intervalError, _roundsError;
  bool _nameDirty = false, _roundsDirty = false, _rangeDirty = false;
  bool _working = false, _leaving = false;
  int _pendingWrites = 0;
  Future<void> _writes = Future.value();

  bool get _editing =>
      _nameFocus.hasFocus ||
      _roundsFocus.hasFocus ||
      _minFocus.hasFocus ||
      _maxFocus.hasFocus;

  @override
  void initState() {
    super.initState();
    _watchFocus(_nameFocus, _saveName);
    _watchFocus(_roundsFocus, _saveRounds);
    _watchFocus(_minFocus, _saveRange);
    _watchFocus(_maxFocus, _saveRange);
  }

  void _watchFocus(FocusNode node, VoidCallback onBlur) {
    node.addListener(() {
      if (!mounted) return;
      setState(() {});
      if (!node.hasFocus) onBlur();
    });
  }

  @override
  void dispose() {
    for (final node in [_nameFocus, _roundsFocus, _minFocus, _maxFocus]) {
      node.dispose();
    }
    _name.dispose();
    _minMinutes.dispose();
    _maxMinutes.dispose();
    _rounds.dispose();
    super.dispose();
  }

  // Serialize partial writes so rapid edits cannot overwrite each other.
  void _enqueue(Future<void> Function(int id) write) {
    final id = widget.group.id;
    setState(() => _pendingWrites++);
    _writes = _writes.then((_) async {
      try {
        await write(id);
      } catch (error) {
        debugPrint('[group_chat] settings autosave failed: $error');
        if (mounted) _notice('群聊设置保存失败，请重新修改');
      } finally {
        if (mounted) setState(() => _pendingWrites--);
      }
    });
  }

  void _saveName() {
    if (!_nameDirty) return;
    _nameDirty = false;
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _nameError = '请填写群聊名字');
      return;
    }
    _enqueue((id) => _store.updateProfile(id, name: name));
  }

  void _saveRounds() {
    if (!_roundsDirty) return;
    _roundsDirty = false;
    final rounds = int.tryParse(_rounds.text);
    if (rounds == null ||
        rounds < 0 ||
        rounds > GroupChatStore.maxRoundSetting) {
      setState(() => _roundsError = '请输入 0–999 的整数。');
      return;
    }
    _enqueue((id) => _store.updateProfile(id, maxHandoffRounds: rounds));
  }

  GroupProactivePolicy _draftPolicy(bool enabled) => GroupProactivePolicy(
    enabled: enabled,
    minMinutes: int.tryParse(_minMinutes.text) ?? 0,
    maxMinutes: int.tryParse(_maxMinutes.text) ?? 0,
  );

  void _saveRange() {
    if (!_rangeDirty || !_proactive) return;
    _rangeDirty = false;
    final policy = _draftPolicy(true);
    if (!policy.isValid) {
      setState(() => _intervalError = '请输入 1–1440 分钟，且最短时间不能大于最长时间。');
      return;
    }
    _lastRange = policy;
    _enqueue((id) => _store.updateProfile(id, proactive: policy));
  }

  void _toggleProactive(bool enabled) {
    FocusScope.of(context).unfocus();
    final policy = GroupProactivePolicy(
      enabled: enabled,
      minMinutes: _lastRange.minMinutes,
      maxMinutes: _lastRange.maxMinutes,
    );
    setState(() {
      _proactive = enabled;
      _intervalError = null;
      if (!enabled && !_draftPolicy(false).isValid) {
        _minMinutes.text = '${policy.minMinutes}';
        _maxMinutes.text = '${policy.maxMinutes}';
      }
      _rangeDirty = false;
    });
    final draft = _draftPolicy(enabled);
    final next = draft.isValid ? draft : policy;
    _lastRange = next;
    _enqueue((id) => _store.updateProfile(id, proactive: next));
  }

  void _commitEditors() {
    _saveName();
    _saveRounds();
    _saveRange();
    FocusScope.of(context).unfocus();
  }

  Future<void> _leave() async {
    if (_leaving || _working) return;
    setState(() => _leaving = true);
    _commitEditors();
    await _writes;
    if (mounted && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context);
    }
  }

  Widget _number(
    TextEditingController controller,
    String label, {
    required FocusNode focus,
    String? fieldLabel,
    VoidCallback? onChanged,
  }) => Builder(
    builder: (context) {
      final theme = TideTheme.of(context);
      return TextField(
        key: ValueKey(label),
        contextMenuBuilder: androidTextContextMenu,
        controller: controller,
        focusNode: focus,
        onTapOutside: (_) => focus.unfocus(),
        enabled: !_working && !_leaving,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        onChanged: (_) => onChanged?.call(),
        style: TextStyle(color: theme.textStrong, fontFamily: 'TideFont'),
        decoration: tideSettingsInputDecoration(
          theme,
          label: fieldLabel ?? label,
        ),
      );
    },
  );

  Widget _fieldError(String error) => Builder(
    builder: (context) => Text(
      error,
      style: TextStyle(
        fontFamily: 'TideFont',
        color: Theme.of(context).colorScheme.error,
        fontSize: 12,
      ),
    ),
  );

  Widget _section(String title, List<Widget> rows) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      TideSettingsSectionHeader(title),
      TideSettingsGroup(rows: rows),
    ],
  );

  void _editInterval() {
    _rangeDirty = true;
    if (_intervalError != null) setState(() => _intervalError = null);
  }

  Widget _toggle({
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) => SwitchListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 16),
    title: Text(title),
    subtitle: TideSettingsDescription(subtitle),
    value: value,
    onChanged: _working || _leaving ? null : onChanged,
  );

  Future<void> _editMembers() async {
    FocusScope.of(context).unfocus();
    await Navigator.push<void>(
      context,
      _route(
        _GroupMembersPage(
          groupId: widget.group.id,
          ids: _ids,
          onChanged: (ids) {
            if (mounted) setState(() => _ids = ids);
          },
        ),
      ),
    );
  }

  Future<void> _dissolve() async {
    _commitEditors();
    setState(() => _working = true);
    await _writes;
    if (!mounted) return;
    final dissolved = await confirmGroupDissolution(context, widget.group);
    if (!mounted) return;
    if (dissolved) {
      Navigator.pop(context, true);
    } else {
      setState(() => _working = false);
    }
  }

  Widget _managementAction(String label, IconData icon, VoidCallback action) =>
      Builder(
        builder: (context) {
          final error = Theme.of(context).colorScheme.error;
          return ListTile(
            title: Text(label, style: TextStyle(color: error)),
            iconColor: error,
            leading: Icon(icon, size: 20),
            onTap: _working ? null : action,
          );
        },
      );
  Future<void> _pickAvatar() async {
    setState(() => _working = true);
    try {
      final image = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: 1024,
      );
      if (!mounted || image == null) return;
      final result = await selectBotAvatarCrop(context, image.path);
      if (mounted && result != null) {
        setState(() => _avatar = result);
        _enqueue((id) => _store.updateProfile(id, avatar: result));
      }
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
  Widget build(BuildContext context) => PopScope<bool>(
    canPop: !_editing && _pendingWrites == 0 && !_working && !_leaving,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) unawaited(_leave());
    },
    child: _page(
      context,
      '群聊设置',
      onBack: _leave,
      (inset) => ListView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: EdgeInsets.fromLTRB(16, inset, 16, 24),
        children: [
          _section('群资料', [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 16, 10),
              child: Row(
                children: [
                  IconButton(
                    tooltip: '更换群聊头像',
                    padding: const EdgeInsets.all(4),
                    onPressed: _working ? null : _pickAvatar,
                    icon: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        SkyTideAvatar(
                          name: _name.text,
                          path: _avatar,
                          size: 48,
                        ),
                        Positioned(
                          right: -2,
                          bottom: -2,
                          child: Builder(
                            builder: (context) {
                              final colors = Theme.of(context).colorScheme;
                              return DecoratedBox(
                                decoration: BoxDecoration(
                                  color: colors.primary,
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: colors.surface,
                                    width: 2,
                                  ),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.all(3),
                                  child: Icon(
                                    Icons.edit_rounded,
                                    size: 11,
                                    color: colors.onPrimary,
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Builder(
                      builder: (context) {
                        final theme = TideTheme.of(context);
                        return TextField(
                          contextMenuBuilder: androidTextContextMenu,
                          controller: _name,
                          focusNode: _nameFocus,
                          onTapOutside: (_) => _nameFocus.unfocus(),
                          maxLength: 32,
                          enabled: !_working && !_leaving,
                          onChanged: (_) => setState(() {
                            _nameDirty = true;
                            _nameError = null;
                          }),
                          style: TextStyle(
                            color: theme.textStrong,
                            fontFamily: 'TideFont',
                          ),
                          decoration: tideSettingsInputDecoration(
                            theme,
                            label: '群聊名字',
                          ).copyWith(counterText: '', errorText: _nameError),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            ListTile(
              title: const Text('群聊成员'),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: WallpaperText(
                      '${_ids.length} 位机器人',
                      secondary: true,
                      style: TextStyle(
                        color: TideTheme.of(context).onGlassWeak,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  const Icon(Icons.chevron_right_rounded, size: 20),
                ],
              ),
              onTap: _working ? null : _editMembers,
            ),
            const Divider(height: 1, indent: 16, endIndent: 16),
            ListTile(
              title: const Text('聊天背景图'),
              trailing: const Icon(Icons.chevron_right_rounded, size: 20),
              onTap: _working
                  ? null
                  : () => Navigator.push<void>(
                      context,
                      _route(ChatBackgroundPage(groupId: widget.group.id)),
                    ),
            ),
          ]),
          _section('发言设置', [
            Column(
              children: [
                _toggle(
                  title: '允许机器人接话',
                  subtitle: '没有合适的接话对象就停下。',
                  value: _handoff,
                  onChanged: (value) {
                    FocusScope.of(context).unfocus();
                    setState(() => _handoff = value);
                    _enqueue((id) => _store.updateProfile(id, handoff: value));
                  },
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('机器人互聊最大轮数'),
                            if (_roundsError case final error?)
                              _fieldError(error)
                            else
                              const TideSettingsDescription(
                                '用户发言后重置，设为 0 则不互聊。',
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      SizedBox(
                        width: 88,
                        child: _number(
                          _rounds,
                          '机器人互聊最大轮数',
                          focus: _roundsFocus,
                          fieldLabel: '轮数',
                          onChanged: () {
                            _roundsDirty = true;
                            if (_roundsError != null) {
                              setState(() => _roundsError = null);
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            Column(
              children: [
                _toggle(
                  title: '群聊主动消息',
                  subtitle: '随机选一位机器人，可选择不发言。',
                  value: _proactive,
                  onChanged: _toggleProactive,
                ),
                if (_proactive)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: _number(
                                _minMinutes,
                                '最短',
                                focus: _minFocus,
                                fieldLabel: '最短（分钟）',
                                onChanged: _editInterval,
                              ),
                            ),
                            const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 8),
                              child: TideSettingsDescription('至'),
                            ),
                            Expanded(
                              child: _number(
                                _maxMinutes,
                                '最长',
                                focus: _maxFocus,
                                fieldLabel: '最长（分钟）',
                                onChanged: _editInterval,
                              ),
                            ),
                          ],
                        ),
                        if (_intervalError case final error?) ...[
                          const SizedBox(height: 6),
                          _fieldError(error),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
          ]),
          _section('群聊管理', [
            _managementAction('删除聊天记录', Icons.delete_outline_rounded, _clear),
            _managementAction('解散群聊', Icons.group_remove_outlined, _dissolve),
          ]),
        ],
      ),
    ),
  );
}

class _GroupMembersPage extends StatefulWidget {
  const _GroupMembersPage({
    required this.groupId,
    required this.ids,
    required this.onChanged,
  });

  final int groupId;
  final List<String> ids;
  final ValueChanged<List<String>> onChanged;

  @override
  State<_GroupMembersPage> createState() => _GroupMembersPageState();
}

class _GroupMembersPageState extends State<_GroupMembersPage> {
  late List<String> _ids = List.of(widget.ids);
  var _bots = _botRows();
  bool _working = false;

  Future<void> _change(String id, {required bool invite}) async {
    if (_working || (!invite && _ids.length <= 1)) return;
    final next = [..._ids];
    if (invite) {
      next.add(id);
    } else {
      next.remove(id);
    }
    setState(() => _working = true);
    try {
      await _store.updateMembers(widget.groupId, next);
      widget.onChanged(next);
      if (mounted) setState(() => _ids = next);
    } catch (error) {
      debugPrint('[group_chat] member update failed: $error');
      if (mounted) _notice('成员更新失败，请重试');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Widget _section(String title) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
    child: WallpaperText(
      title,
      style: TextStyle(
        color: TideTheme.of(context).textStrong,
        fontSize: 15,
        fontWeight: FontWeight.w700,
      ),
    ),
  );

  Widget _member(
    String id,
    Map<String, dynamic>? data, {
    required bool joined,
  }) {
    final member = data == null
        ? const GroupMember('', '已删除的机器人', '')
        : GroupMember.fromBot(data);
    final canAct = !_working && (!joined || _ids.length > 1);
    final disabled = isBotDisabled(data?['is_disabled']);
    return Padding(
      key: ValueKey('group-member:$id'),
      padding: const EdgeInsets.only(bottom: 10),
      child: ConversationListCard(
        bot: {
          'name': member.name,
          'avatar': member.avatar,
          'is_disabled': disabled,
          'preview': '已禁用',
        },
        showPreview: disabled,
        trailing: Padding(
          padding: const EdgeInsets.only(left: 8),
          child: Semantics(
            label: '${joined ? '踢出' : '邀请'} ${member.name}',
            button: true,
            child: TideGlassIsland(
              compact: true,
              accent: joined
                  ? Theme.of(context).colorScheme.error
                  : TideTheme.of(context).primary,
              onPressed: canAct ? () => _change(id, invite: !joined) : null,
              child: Text(
                joined ? '踢出' : '邀请',
                style: TextStyle(
                  fontFamily: 'TideFont',
                  fontWeight: FontWeight.w600,
                  color: canAct ? null : TideTheme.of(context).textFaint,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => _page(
    context,
    '群聊成员',
    (inset) => FutureBuilder(
      future: _bots,
      builder: (context, snapshot) {
        final bots = snapshot.data;
        if (bots == null) {
          return Center(
            child: snapshot.hasError
                ? TextButton(
                    onPressed: () => setState(() => _bots = _botRows()),
                    child: const Text('重新加载'),
                  )
                : const CircularProgressIndicator(),
          );
        }
        final available = bots.entries
            .where(
              (entry) =>
                  !_ids.contains(entry.key) &&
                  !isBotDisabled(entry.value['is_disabled']),
            )
            .toList();
        return ListView(
          padding: EdgeInsets.fromLTRB(16, inset + 4, 16, 32),
          children: [
            _section('已加入的机器人'),
            for (final id in _ids) _member(id, bots[id], joined: true),
            if (_ids.length <= 1)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                child: WallpaperText(
                  '群聊至少保留一位机器人',
                  style: TextStyle(
                    color: TideTheme.of(context).textWeak,
                    fontSize: 12,
                  ),
                  secondary: true,
                ),
              ),
            _section('可邀请的机器人'),
            if (available.isEmpty)
              const TideMaterialCard(child: ListTile(title: Text('没有可邀请的机器人')))
            else
              for (final entry in available)
                _member(entry.key, entry.value, joined: false),
          ],
        );
      },
    ),
  );
}
