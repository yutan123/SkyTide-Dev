part of 'ui_group_chat.dart';

class GroupChatPage extends StatefulWidget {
  const GroupChatPage({super.key, required this.group});
  final GroupChat group;

  @override
  State<GroupChatPage> createState() => _GroupChatPageState();
}

class _GroupChatPageState extends State<GroupChatPage>
    with WidgetsBindingObserver {
  late GroupChat _group = widget.group;
  Map<String, Map<String, dynamic>> _bots = {};
  List<GroupMessage> _messages = [];
  late final _input = _GroupInputController(() => _mentionRoster);
  final _inputFocus = FocusNode();
  final _scroll = ScrollController();
  AudioRecorder? _recorder;
  AudioPlayer? _player;
  AICancellationToken? _request;
  Completer<void>? _turnDone;
  bool _interrupting = false;
  String? _recordingPath, _target, _speaking, _userAvatar;
  bool _loading = true, _loadFailed = false, _showAvatar = false;
  bool _voiceMode = false, _recording = false, _audioBusy = false;
  bool _moreLoading = false;
  int _voiceGeneration = 0, _limit = 60;
  String _userName = '我';
  Timer? _recordingTimer;

  List<GroupMember> get _members => [
    for (final id in _group.memberIds)
      if (_bots[id] case final row?)
        if (!isBotDisabled(row['is_disabled'])) GroupMember.fromBot(row),
  ];

  GroupMentionRoster get _mentionRoster => GroupMentionRoster(_members);

  bool get _busy => _request != null || _audioBusy || _recording;

  bool _isStop(String text, List<GroupMention> mentions) {
    for (final mention in mentions.reversed) {
      text = text.replaceRange(mention.start, mention.end, '');
    }
    return isGroupStopRequest(text);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final db = DBManager();
      final group = await _store.get(_group.id);
      if (group == null) throw StateError('群聊不存在');
      final bots = await _botRows();
      final messages = await _store.history(group.id, limit: _limit);
      final avatar = await db.getKV('user_avatar');
      final name = await db.getKV('user_name');
      final showAvatar = await db.getKV('show_chat_avatar') == 'true';
      if (!mounted) return;
      setState(() {
        _group = group;
        _bots = bots;
        _messages = messages;
        _userName = name?.trim().isNotEmpty == true ? name! : '我';
        _userAvatar = avatar;
        _showAvatar = showAvatar;
        _loading = false;
        _loadFailed = false;
        if (!_members.any((m) => m.id == _target)) _target = null;
      });
    } catch (_) {
      if (mounted)
        setState(() {
          _loading = false;
          _loadFailed = true;
        });
    }
  }

  Future<void> _older() async {
    if (_moreLoading || _busy || _messages.length < _limit) return;
    setState(() => _moreLoading = true);
    try {
      final messages = await _store.history(_group.id, limit: _limit + 60);
      if (mounted)
        setState(() {
          _limit += 60;
          _messages = messages;
        });
    } catch (_) {
      if (mounted) _notice('读取更早的消息失败');
    } finally {
      if (mounted) setState(() => _moreLoading = false);
    }
  }

  Future<void> _append(GroupMessage message) async {
    final groupId = _group.id;
    final id = await _store.append(groupId, message);
    final saved = await _store.message(groupId, id);
    if (saved != null) {
      unawaited(
        PluginService.instance
            .groupMessageEvent(groupId, saved)
            .catchError((Object _) {}),
      );
    }
    final messages = await _store.history(groupId, limit: _limit);
    if (!mounted) return;
    setState(() => _messages = messages);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) {
        unawaited(
          _scroll.animateTo(
            0,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOut,
          ),
        );
      }
    });
  }

  Future<GroupAttachment> _saveAttachment(
    String kind,
    String source,
    String name,
  ) async {
    final docs = await getApplicationDocumentsDirectory();
    final root = Directory(
      p.join(docs.path, GroupChatStore.mediaDirectory, '${_group.id}'),
    );
    await root.create(recursive: true);
    final dir = await root.createTemp('attachment_');
    final safeName = p
        .basename(name.replaceAll('\\', '/'))
        .replaceAll(RegExp(r'[^\w\u4e00-\u9fff. -]'), '_');
    final copy = await File(source).copy(
      p.join(
        dir.path,
        safeName.isEmpty || safeName == '.' || safeName == '..'
            ? 'attachment'
            : safeName,
      ),
    );
    return GroupAttachment(kind, copy.path, name);
  }

  Future<void> _pickAttachment() async {
    final kind = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final entry in const {
              'image': '图片',
              'video': '视频',
              'file': '文件',
              'sticker': '表情包',
            }.entries)
              ListTile(
                title: Text(entry.value),
                onTap: () => Navigator.pop(ctx, entry.key),
              ),
          ],
        ),
      ),
    );
    if (kind == null || !mounted || _busy) return;
    try {
      String? path;
      String? caption;
      if (kind == 'sticker') {
        final stickers = await DBManager().queryStickers();
        if (!mounted) return;
        if (stickers.isEmpty) {
          _notice('没有可用的表情包');
          return;
        }
        path = await showModalBottomSheet<String>(
          context: context,
          builder: (ctx) => GridView.count(
            padding: const EdgeInsets.all(12),
            crossAxisCount: 4,
            children: [
              for (final sticker in stickers)
                if (sticker['file_path'] case final String file)
                  IconButton(
                    tooltip: sticker['emotion']?.toString() ?? '发送表情包',
                    onPressed: () => Navigator.pop(ctx, file),
                    icon: Image.file(
                      File(file),
                      errorBuilder: (_, _, _) => const Icon(Icons.broken_image),
                    ),
                  ),
            ],
          ),
        );
        caption = '表情包';
      } else {
        final result = await FilePicker.platform.pickFiles(
          type: switch (kind) {
            'image' => FileType.image,
            'video' => FileType.video,
            _ => FileType.any,
          },
        );
        final picked = result?.files.single;
        path = picked?.path;
        caption = picked?.name;
      }
      if (path == null || !mounted || _busy) return;
      final attachment = await _saveAttachment(
        kind,
        path,
        caption ?? p.basename(path),
      );
      if (!mounted || _busy) return;
      await _run(text: _input.text.trim(), attachment: attachment);
    } catch (_) {
      if (mounted) _notice('无法发送附件');
    }
  }

  Future<void> _run({
    String? text,
    bool voice = false,
    GroupAttachment? attachment,
  }) async {
    final mentions = text == null || voice
        ? const <GroupMention>[]
        : _mentionRoster.parse(text);
    final stopRequested = text != null && _isStop(text, mentions);
    if (stopRequested && _turnDone != null) {
      if (_interrupting) return;
      _interrupting = true;
      try {
        _request?.cancel();
        await _turnDone?.future;
      } finally {
        _interrupting = false;
      }
      if (!mounted) return;
    }
    if (_busy || _loading || _loadFailed || _moreLoading) return;
    final token = AICancellationToken();
    final done = Completer<void>();
    _turnDone = done;
    setState(() => _request = token);
    final selected = _target;
    Timer? deadline;
    try {
      final bots = await _botRows();
      token.throwIfCancelled();
      if (!mounted) return;
      setState(() => _bots = bots);
      final members = _members;
      final addressed = resolveGroupMentionTargets(mentions, members);
      final hasMentions = mentions.isNotEmpty;
      final turn = GroupTurn(
        members,
        budget: _group.handoff && !stopRequested
            ? GroupTurn.safetyRequestLimit
            : 1,
      );
      final previous = hasMentions ? null : await _store.lastSpeaker(_group.id);
      token.throwIfCancelled();
      var speaker = hasMentions
          ? addressed.firstOrNull
          : turn.first(
              target: stopRequested ? null : selected,
              previous: previous,
              text: text,
              last: _messages.lastOrNull,
            );
      if (speaker == null && !hasMentions && selected != null) {
        setState(() => _target = null);
        _notice('指定的机器人已不可用，请重新选择');
        return;
      }
      if (text != null) {
        await _append(
          GroupMessage(
            null,
            _userName,
            text,
            DateTime.now().millisecondsSinceEpoch,
            mentions: mentions,
            attachment: attachment,
          ),
        );
        if (mounted && _input.text.trim() == text && !voice) _input.clear();
      }
      token.throwIfCancelled();
      if (speaker == null) {
        _notice(hasMentions ? '点名的机器人已不可用' : '群里没有可发言的机器人');
        return;
      }
      if (!hasMentions && _group.handoff && !stopRequested) {
        deadline = Timer(GroupTurn.safetyDuration, token.cancel);
      }
      var initial = text == null;
      var addressedIndex = 0;
      var chainTokens = 0;
      while (speaker != null) {
        final current = speaker;
        token.throwIfCancelled();
        final currentTurn = hasMentions ? GroupTurn(members, budget: 1) : turn;
        currentTurn.start(current);
        final history = await _store.contextHistory(
          _group.id,
          groupContextBudget(bots[current.id]!),
        );
        token.throwIfCancelled();
        if (mounted) setState(() => _speaking = current.name);
        final result = await AIManager().sendMessage(
          botId: current.id,
          text: currentTurn.input(
            speaker: current,
            groupName: _group.name,
            history: history,
            voice: voice,
            initial: initial,
            addressed: hasMentions,
          ),
          task: AIRequestTask.groupChat,
          groupId: _group.id,
          groupStopRequested: stopRequested,
          groupAttachmentIds: {
            for (final message in history)
              if (message.attachment != null && message.id != null) message.id!,
          },
          cancellationToken: token,
        );
        token.throwIfCancelled();
        if (stopRequested || result['group_silent'] == true) break;
        chainTokens += (result['group_total_tokens'] as int? ?? 0).clamp(
          0,
          GroupTurn.safetyTokenLimit,
        );
        GroupMember? handoff;
        if (result['success'] != true) {
          if (mounted)
            _notice('${current.name}未能回复：${result['error'] ?? '请求失败'}');
        } else if (result['silent'] != true) {
          try {
            final reply = currentTurn.parse(result['reply']?.toString() ?? '');
            final sources =
                result['search_sources'] as List<Map<String, String>>? ??
                const [];
            if (reply.text.isNotEmpty || sources.isNotEmpty) {
              final message = GroupMessage(
                current.id,
                current.name,
                reply.text,
                DateTime.now().millisecondsSinceEpoch,
                sources: sources,
              );
              await _append(message);
              token.throwIfCancelled();
              if (voice && reply.text.isNotEmpty)
                await _speak(current, reply.text, token);
              handoff = reply.next;
            }
            final sticker = result['sticker'] as Map?;
            for (final item in [
              ('image', result['image_path'], '生成的图片'),
              ('sticker', sticker?['file_path'], '表情包'),
            ]) {
              final path = item.$2;
              if (path is! String || path.isEmpty) continue;
              token.throwIfCancelled();
              final media = await _saveAttachment(
                item.$1,
                path,
                '${item.$3}${p.extension(path)}',
              );
              token.throwIfCancelled();
              await _append(
                GroupMessage(
                  current.id,
                  current.name,
                  '',
                  DateTime.now().millisecondsSinceEpoch,
                  attachment: media,
                ),
              );
            }
          } on FormatException {
            if (mounted) _notice('${current.name}没有返回有效的群聊消息');
          }
        }
        speaker = hasMentions
            ? (++addressedIndex < addressed.length
                  ? addressed[addressedIndex]
                  : null)
            : chainTokens < GroupTurn.safetyTokenLimit
            ? handoff
            : null;
        initial = false;
      }
    } on AICancelledException {
      // Already-delivered messages remain in this group.
    } catch (_) {
      if (mounted && !token.isCancelled) _notice('群聊请求失败，请重试');
    } finally {
      deadline?.cancel();
      if (mounted) {
        try {
          final messages = await _store.history(_group.id, limit: _limit);
          if (mounted) setState(() => _messages = messages);
        } catch (_) {
          // The group may have been removed.
        }
      }
      _turnDone = null;
      if (mounted)
        setState(() {
          _request = null;
          _speaking = null;
        });
      done.complete();
    }
  }

  Future<void> _speak(
    GroupMember member,
    String text,
    AICancellationToken token,
  ) async {
    final model = _bots[member.id]?['tts_model']?.toString().trim() ?? '';
    if (model.isEmpty) return;
    String? path;
    StreamSubscription<void>? complete;
    Timer? timer;
    final done = Completer<void>();
    void finish() {
      if (!done.isCompleted) done.complete();
    }

    try {
      path = await AIManager().generateTTS(
        text,
        model,
        cancellationToken: token,
      );
      token.throwIfCancelled();
      if (path == null || path.isEmpty) {
        if (mounted) _notice('${member.name}的语音合成失败，已保留文字');
        return;
      }
      final player = _player ??= AudioPlayer();
      complete = player.onPlayerComplete.listen((_) => finish());
      token.addOnCancel(finish);
      timer = Timer(const Duration(seconds: 90), finish);
      await player.play(DeviceFileSource(path));
      await done.future;
    } catch (_) {
      if (mounted && !token.isCancelled) _notice('${member.name}的语音播放失败，已保留文字');
    } finally {
      token.removeOnCancel(finish);
      timer?.cancel();
      await complete?.cancel();
      try {
        await _player?.stop();
      } catch (_) {}
      if (path != null && path.isNotEmpty) {
        try {
          await File(path).delete();
        } catch (_) {}
      }
    }
  }

  Future<void> _voiceButton() async {
    if (_audioBusy || _request != null || _moreLoading || !_voiceMode) return;
    final generation = _voiceGeneration;
    final recorder = _recorder ??= AudioRecorder();
    final wasRecording = _recording;
    String? transcript;
    setState(() => _audioBusy = true);
    try {
      if (!wasRecording) {
        if (!await AppPermissions.microphone(context) ||
            !mounted ||
            generation != _voiceGeneration)
          return;
        final tmp = await getTemporaryDirectory();
        if (!mounted || generation != _voiceGeneration) return;
        final path =
            '${tmp.path}/group_call_${DateTime.now().microsecondsSinceEpoch}.wav';
        _recordingPath = path;
        await recorder.start(
          const RecordConfig(
            encoder: AudioEncoder.wav,
            sampleRate: 16000,
            numChannels: 1,
            echoCancel: true,
            noiseSuppress: true,
          ),
          path: path,
        );
        if (mounted && generation == _voiceGeneration) {
          setState(() => _recording = true);
          _recordingTimer = Timer(const Duration(seconds: 60), _voiceButton);
        } else {
          await _discardRecording();
        }
      } else {
        _recordingTimer?.cancel();
        final path = await recorder.stop();
        if (!mounted || generation != _voiceGeneration || path == null) return;
        setState(() => _recording = false);
        final chosen = _members.where((m) => m.id == _target).firstOrNull;
        final stt = [if (chosen != null) chosen, ..._members]
            .where(
              (m) =>
                  _bots[m.id]?['stt_model']?.toString().trim().isNotEmpty ==
                  true,
            )
            .firstOrNull;
        if (stt == null) {
          _notice('请先为至少一位群成员配置语音识别模型');
          return;
        }
        final token = AICancellationToken();
        setState(() => _request = token);
        try {
          transcript = await AIManager().transcribeAudio(
            botId: stt.id,
            audioPath: path,
            cancellationToken: token,
          );
          if (mounted &&
              !token.isCancelled &&
              transcript?.trim().isNotEmpty != true) {
            _notice('没识别到语音，可以重试或退出语音发送文字');
          }
          if (token.isCancelled) transcript = null;
        } finally {
          _request = null;
        }
      }
    } catch (_) {
      if (mounted && generation == _voiceGeneration) _notice('语音处理失败，请重试');
      await _discardRecording();
    } finally {
      if (wasRecording) await _deleteRecordingFile();
      if (mounted)
        setState(() {
          _audioBusy = false;
          if (wasRecording) _recording = false;
        });
    }
    if (mounted &&
        generation == _voiceGeneration &&
        transcript?.trim().isNotEmpty == true) {
      await _run(text: transcript!.trim(), voice: true);
    }
  }

  Future<void> _deleteRecordingFile() async {
    final path = _recordingPath;
    _recordingPath = null;
    if (path != null) {
      try {
        await File(path).delete();
      } catch (_) {}
    }
  }

  Future<void> _discardRecording() async {
    try {
      await _recorder?.cancel();
    } catch (_) {}
    await _deleteRecordingFile();
  }

  void _endVoice() {
    ++_voiceGeneration;
    _recordingTimer?.cancel();
    _request?.cancel();
    final discardNow = _recording && !_audioBusy;
    setState(() {
      _voiceMode = false;
      _recording = false;
      if (discardNow) _audioBusy = true;
    });
    if (discardNow) {
      unawaited(
        _discardRecording().whenComplete(() {
          if (mounted) setState(() => _audioBusy = false);
        }),
      );
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && _voiceMode) _endVoice();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ++_voiceGeneration;
    _recordingTimer?.cancel();
    _request?.cancel();
    unawaited(_discardRecording().whenComplete(() => _recorder?.dispose()));
    unawaited(_player?.dispose() ?? Future<void>.value());
    _input.dispose();
    _inputFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _selectSpeaker() async {
    final selection = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              leading: const Icon(Icons.shuffle_rounded),
              title: const Text('自动轮流'),
              onTap: () => Navigator.pop(context, ''),
            ),
            for (final m in _members)
              ListTile(
                leading: SkyTideAvatar(name: m.name, path: m.avatar, size: 34),
                title: Text(m.name),
                trailing: _target == m.id
                    ? const Icon(Icons.check_rounded)
                    : null,
                onTap: () => Navigator.pop(context, m.id),
              ),
          ],
        ),
      ),
    );
    if (mounted && selection != null) {
      setState(() => _target = selection.isEmpty ? null : selection);
    }
  }

  Widget _mentionPicker() => ListenableBuilder(
    listenable: Listenable.merge([_input, _inputFocus]),
    builder: (context, _) {
      final selection = _input.selection;
      if (!_inputFocus.hasFocus || !selection.isCollapsed) {
        return const SizedBox.shrink();
      }
      final roster = _mentionRoster;
      final match = roster.suggestions(_input.text, selection.end);
      if (match == null) return const SizedBox.shrink();
      final theme = TideTheme.of(context);
      final screen = MediaQuery.sizeOf(context);
      final keyboard = MediaQuery.viewInsetsOf(context).bottom;
      return Material(
        color: theme.surface,
        elevation: 8,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: ((screen.height - keyboard) * .42).clamp(56, 220),
          ),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.symmetric(vertical: 4),
            children: [
              for (final label in match.labels)
                ListTile(
                  dense: true,
                  leading: SkyTideAvatar(
                    name: roster.labels[label]!.name,
                    path: roster.labels[label]!.avatar,
                    size: 32,
                  ),
                  title: Text(label, style: TextStyle(color: theme.textStrong)),
                  onTap: () {
                    final text = _input.text;
                    final alreadySeparated = RegExp(
                      r'^\s',
                    ).hasMatch(text.substring(match.end));
                    final tail = alreadySeparated ? '' : ' ';
                    final replacement = '@$label$tail';
                    _input.value = TextEditingValue(
                      text: text.replaceRange(
                        match.start,
                        match.end,
                        replacement,
                      ),
                      selection: TextSelection.collapsed(
                        offset:
                            match.start +
                            replacement.length +
                            (alreadySeparated ? 1 : 0),
                      ),
                    );
                    _inputFocus.requestFocus();
                  },
                ),
            ],
          ),
        ),
      );
    },
  );

  Widget _attachmentTile(GroupAttachment attachment) {
    final file = File(attachment.path);
    if (attachment.kind == 'image' || attachment.kind == 'sticker') {
      return ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: attachment.kind == 'sticker' ? 130 : 270,
          maxHeight: 240,
        ),
        child: Image.file(
          file,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => const Text('图片不可用'),
        ),
      );
    }
    return TextButton.icon(
      icon: Icon(
        attachment.kind == 'video'
            ? Icons.play_circle_outline
            : Icons.file_download_outlined,
      ),
      label: Text(
        attachment.name,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      onPressed: () async {
        if (!await file.exists()) {
          _notice('附件不可用');
          return;
        }
        if (!mounted) return;
        if (attachment.kind == 'video') {
          await Navigator.of(
            context,
          ).push(_route<void>(ChatVideoPlayerPage(path: file.path)));
        } else {
          try {
            await DataTransfer.save(
              file,
              attachment.name,
              'application/octet-stream',
            );
          } catch (_) {
            if (mounted) _notice('保存附件失败');
          }
        }
      },
    );
  }

  Widget _bubble(GroupMessage m) {
    final theme = TideTheme.of(context);
    final show =
        !m.isUser || theme.chatLook.avatarVisibility.resolve(_showAvatar);
    final name = m.isUser
        ? _userName
        : _bots[m.senderId]?['name']?.toString() ?? m.senderName;
    final avatar = show
        ? SkyTideAvatar(
            name: name,
            path: m.isUser
                ? _userAvatar
                : _bots[m.senderId]?['avatar']?.toString(),
            size: 36,
            radius: 9,
          )
        : null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: m.isUser
            ? MainAxisAlignment.end
            : MainAxisAlignment.start,
        children: [
          if (!m.isUser && avatar != null) ...[
            avatar,
            const SizedBox(width: 8),
          ],
          Flexible(
            child: Column(
              crossAxisAlignment: m.isUser
                  ? CrossAxisAlignment.end
                  : CrossAxisAlignment.start,
              children: [
                if (!m.isUser)
                  Padding(
                    padding: const EdgeInsets.only(left: 3, bottom: 4),
                    child: Text(
                      name,
                      style: TextStyle(
                        color: theme.onBackgroundStrong,
                        fontSize: 12,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                if (m.text.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 13,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: m.isUser
                          ? Color.alphaBlend(
                              theme.primary.withValues(alpha: .25),
                              theme.surface,
                            )
                          : theme.surface,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: SelectableText.rich(
                      _mentionSpan(context, m.text, m.mentions),
                      style: TextStyle(color: theme.textStrong, fontSize: 15),
                    ),
                  ),
                if (m.attachment case final attachment?)
                  _attachmentTile(attachment),
                for (final source in m.sources)
                  if (Uri.tryParse(source['url'] ?? '') case final uri?)
                    if (const {'https', 'http'}.contains(uri.scheme) &&
                        uri.host.isNotEmpty)
                      TextButton(
                        onPressed: () => launchUrl(
                          uri,
                          mode: LaunchMode.externalApplication,
                        ),
                        child: Text(
                          source['title'] ?? uri.host,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
              ],
            ),
          ),
          if (m.isUser && avatar != null) ...[const SizedBox(width: 8), avatar],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = TideTheme.of(context);
    final target = _members.where((m) => m.id == _target).firstOrNull;
    final ready = !_loading && !_loadFailed && !_busy && !_moreLoading;
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) return;
        if (_voiceMode) {
          _endVoice();
        } else {
          _request?.cancel();
        }
      },
      child: _page(
        context,
        _group.name,
        (inset) => Column(
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  _loading
                      ? const Center(child: CircularProgressIndicator())
                      : _loadFailed
                      ? Center(
                          child: TextButton(
                            onPressed: () {
                              setState(() => _loading = true);
                              unawaited(_load());
                            },
                            child: const Text('重新加载群聊'),
                          ),
                        )
                      : _messages.isEmpty
                      ? Center(
                          child: Padding(
                            padding: EdgeInsets.only(top: inset),
                            child: Text(
                              '发条消息，或者让机器人先聊。',
                              style: TextStyle(color: theme.onBackgroundStrong),
                            ),
                          ),
                        )
                      : ListView.builder(
                          controller: _scroll,
                          reverse: true,
                          padding: EdgeInsets.only(top: inset + 8, bottom: 6),
                          itemCount:
                              _messages.length +
                              (_messages.length >= _limit ? 1 : 0),
                          itemBuilder: (_, i) => i == _messages.length
                              ? Center(
                                  child: TextButton(
                                    onPressed: ready ? _older : null,
                                    child: const Text('加载更早的消息'),
                                  ),
                                )
                              : _bubble(_messages[_messages.length - i - 1]),
                        ),
                  if (ready && !_voiceMode)
                    Positioned(
                      left: 12,
                      right: 12,
                      bottom: 0,
                      child: _mentionPicker(),
                    ),
                ],
              ),
            ),
            if (!_loading && !_loadFailed)
              SafeArea(
                top: false,
                minimum: const EdgeInsets.fromLTRB(12, 6, 12, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        TextButton.icon(
                          onPressed: ready && _members.isNotEmpty
                              ? _selectSpeaker
                              : null,
                          icon: const Icon(
                            Icons.alternate_email_rounded,
                            size: 16,
                          ),
                          label: Text(
                            target?.name ?? '自动发言',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        TextButton(
                          onPressed: ready && _members.isNotEmpty
                              ? () => _run(voice: _voiceMode)
                              : null,
                          child: const Text('让机器人聊'),
                        ),
                        if (_request != null)
                          TextButton(
                            onPressed: () => _request?.cancel(),
                            child: const Text('停止'),
                          ),
                      ],
                    ),
                    if (_speaking != null || _audioBusy)
                      Padding(
                        padding: const EdgeInsets.only(left: 8, bottom: 6),
                        child: Text(
                          _speaking != null ? '$_speaking 正在回复…' : '正在处理语音…',
                          style: TextStyle(color: theme.onBackgroundStrong),
                        ),
                      ),
                    Row(
                      children: [
                        if (!_voiceMode)
                          _action(
                            context,
                            Icons.add_rounded,
                            '发送附件',
                            ready ? _pickAttachment : null,
                          ),
                        Expanded(
                          child: _voiceMode
                              ? FilledButton.tonalIcon(
                                  onPressed:
                                      !_audioBusy &&
                                          _request == null &&
                                          !_moreLoading
                                      ? _voiceButton
                                      : null,
                                  icon: Icon(
                                    _recording
                                        ? Icons.stop_rounded
                                        : Icons.mic_rounded,
                                  ),
                                  label: Text(_recording ? '结束录音并发送' : '开始录音'),
                                )
                              : TextField(
                                  controller: _input,
                                  focusNode: _inputFocus,
                                  minLines: 1,
                                  maxLines: 4,
                                  maxLength: 2400,
                                  textCapitalization:
                                      TextCapitalization.sentences,
                                  decoration: InputDecoration(
                                    hintText: '发消息',
                                    counterText: '',
                                    filled: true,
                                    fillColor: theme.surface,
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(22),
                                      borderSide: BorderSide.none,
                                    ),
                                  ),
                                ),
                        ),
                        const SizedBox(width: 8),
                        if (_voiceMode)
                          _action(
                            context,
                            Icons.call_end_rounded,
                            '结束群语音',
                            _endVoice,
                          )
                        else
                          ListenableBuilder(
                            listenable: _input,
                            builder: (context, _) => _action(
                              context,
                              Icons.send_rounded,
                              '发送',
                              ready ||
                                      (_turnDone != null &&
                                          _isStop(
                                            _input.text,
                                            _mentionRoster.parse(_input.text),
                                          ))
                                  ? () {
                                      final text = _input.text.trim();
                                      if (text.isNotEmpty) {
                                        unawaited(_run(text: text));
                                      }
                                    }
                                  : null,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
          ],
        ),
        subtitle: _voiceMode ? '群语音 · 手动录音' : '${_group.memberIds.length} 位机器人',
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _action(
              context,
              Icons.call_rounded,
              '群语音',
              ready && !_voiceMode && _members.isNotEmpty
                  ? () {
                      FocusScope.of(context).unfocus();
                      setState(() => _voiceMode = true);
                    }
                  : null,
            ),
            const SizedBox(width: 5),
            _action(
              context,
              Icons.settings_outlined,
              '群聊设置',
              ready && !_voiceMode
                  ? () async {
                      await Navigator.push(
                        context,
                        _route(_GroupSettingsPage(group: _group)),
                      );
                      if (!mounted) return;
                      setState(() => _loading = true);
                      await _load();
                    }
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}

TextSpan _mentionSpan(
  BuildContext context,
  String text,
  List<GroupMention> mentions, {
  TextStyle? style,
}) {
  final blue = TideTheme.of(context).isDark
      ? const Color(0xff89bdff)
      : const Color(0xff154fb0);
  final spans = <TextSpan>[];
  var offset = 0;
  for (final mention in mentions) {
    if (offset < mention.start)
      spans.add(TextSpan(text: text.substring(offset, mention.start)));
    spans.add(
      TextSpan(
        text: text.substring(mention.start, mention.end),
        style: TextStyle(color: blue, fontWeight: FontWeight.w600),
      ),
    );
    offset = mention.end;
  }
  if (offset < text.length) spans.add(TextSpan(text: text.substring(offset)));
  return TextSpan(style: style, children: spans);
}

class _GroupInputController extends TextEditingController {
  _GroupInputController(this.roster);
  final GroupMentionRoster Function() roster;

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    if (withComposing &&
        value.isComposingRangeValid &&
        !value.composing.isCollapsed) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }
    return _mentionSpan(context, text, roster().parse(text), style: style);
  }
}
