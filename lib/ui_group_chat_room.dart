part of 'ui_group_chat.dart';

class GroupChatPage extends StatefulWidget {
  const GroupChatPage({super.key, required this.group});
  final GroupChat group;

  @override
  State<GroupChatPage> createState() => _GroupChatPageState();
}

class _GroupChatPageState extends State<GroupChatPage>
    with WidgetsBindingObserver, ChatEmojiPanel<GroupChatPage> {
  late GroupChat _group = widget.group;
  Map<String, Map<String, dynamic>> _bots = {};
  List<GroupMessage> _messages = [];
  final _pending = <GroupAttachment>[];
  final _expandedMediaGroups = <String>{};
  late final _input = _GroupInputController(() => _mentionRoster);
  final _inputFocus = FocusNode();
  final _scroll = ScrollController();
  AudioRecorder? _recorder;
  AudioPlayer? _player;
  AICancellationToken? _request;
  Completer<void>? _turnDone;
  bool _interrupting = false;
  String? _recordingPath, _speaking, _userAvatar;
  bool _loading = true, _loadFailed = false, _showAvatar = false;
  bool _showTime = true, _showSources = false, _dimParentheticals = true;
  bool _voiceMode = false, _recording = false, _audioBusy = false;
  bool _moreLoading = false;
  int _voiceGeneration = 0, _limit = 60;
  String _userName = '我';
  Timer? _recordingTimer;
  StreamSubscription<int>? _groupMessages;
  final _proactiveService = GroupProactiveService.instance;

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
    _inputFocus.addListener(_closeEmojiOnFocus);
    WidgetsBinding.instance.addObserver(this);
    _proactiveService.status.addListener(_onProactiveStatus);
    _groupMessages = GroupChatStore.messageChanges.listen((id) {
      if (id == _group.id && _turnDone == null) unawaited(_reloadIncoming());
    });
    unawaited(_load());
  }

  void _onProactiveStatus() {
    if (mounted) setState(() {});
  }

  Future<void> _reloadIncoming() async {
    try {
      final messages = await _store.history(_group.id, limit: _limit);
      if (!mounted || _turnDone != null || _loading || _moreLoading) return;
      final previous = _messages.lastOrNull?.id ?? 0;
      if ((messages.lastOrNull?.id ?? 0) <= previous) return;
      final atLatest = !_scroll.hasClients || _scroll.offset < 48;
      setState(() => _messages = messages);
      if (atLatest) _scrollToLatest();
    } catch (error) {
      debugPrint('[group_chat] incoming message reload failed: $error');
    }
  }

  Future<void> _load() async {
    try {
      final db = DBManager();
      final group = await _store.get(_group.id);
      if (group == null) throw StateError('群聊不存在');
      final background = group.background;
      final hasLocal =
          background != null &&
          background.isNotEmpty &&
          await File(background).exists();
      final bots = await _botRows();
      final messages = await _store.history(group.id, limit: _limit);
      final avatar = await db.getKV('user_avatar');
      final name = await db.getKV('user_name');
      final preferences = await db.readPlainSettings(const [
        'show_chat_avatar',
        'show_message_time',
        'show_web_search_sources',
        'dim_parenthetical_text',
      ]);
      if (!mounted) return;
      setState(() {
        _group = group;
        _localBackground = hasLocal ? background : null;
        _bots = bots;
        _messages = messages;
        _userName = name?.trim().isNotEmpty == true ? name! : '我';
        _userAvatar = avatar;
        _showAvatar = preferences['show_chat_avatar'] == 'true';
        _showTime = preferences['show_message_time'] != 'false';
        _showSources = preferences['show_web_search_sources'] == 'true';
        _dimParentheticals = preferences['dim_parenthetical_text'] != 'false';
        _loading = false;
        _loadFailed = false;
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
    await appendGroupMessage(_store, groupId, message);
    final messages = await _store.history(groupId, limit: _limit);
    if (!mounted) return;
    setState(() => _messages = messages);
    _scrollToLatest();
  }

  void _scrollToLatest() {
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

  bool _emojiOpen = false;
  String? _localBackground;

  @override
  TextEditingController get emojiInput => _input;
  @override
  FocusNode get emojiFocus => _inputFocus;

  void _toggleEmoji() {
    if (_emojiOpen) {
      closeEmojiPanel();
      if (TideTheme.of(context).usesMessagingLayout) _inputFocus.requestFocus();
    } else {
      _inputFocus.unfocus();
      setState(() => _emojiOpen = true);
      unawaited(preloadChatEmoji());
    }
  }

  @override
  void closeEmojiPanel() {
    if (_emojiOpen) setState(() => _emojiOpen = false);
  }

  void _closeEmojiOnFocus() {
    if (_inputFocus.hasFocus) closeEmojiPanel();
  }

  @override
  void selectChatEmoji(ChatEmojiAsset emoji) {
    final value = _input.value;
    final start = value.selection.isValid
        ? value.selection.start
        : value.text.length;
    final end = value.selection.isValid
        ? value.selection.end
        : value.text.length;
    _input.value = TextEditingValue(
      text: value.text.replaceRange(start, end, emoji.glyph),
      selection: TextSelection.collapsed(offset: start + emoji.glyph.length),
    );
    closeEmojiPanel();
    if (value.text.isEmpty && _pending.isEmpty) _send();
  }

  @override
  void selectChatSticker(Map<String, dynamic> sticker) {
    final path = sticker['file_path'];
    if (path is! String || path.isEmpty || _busy) return;
    setState(() {
      _pending.removeWhere((item) => item.kind == 'sticker');
      _pending.add(GroupAttachment('sticker', path, '表情包'));
    });
    closeEmojiPanel();
    if (_input.text.trim().isEmpty && _pending.length == 1) _send();
  }

  Future<void> _openAttachmentMenu(BuildContext anchor) async {
    if (TideTheme.of(context).isTelegram) {
      _inputFocus.unfocus();
      closeEmojiPanel();
      final result = await showChatTelegramAttachments(context);
      if (!mounted || result == null) return;
      if (result.paths.isEmpty) {
        await _pickAttachment(result.kind);
      } else if (!_busy) {
        setState(
          () => _pending.addAll([
            for (final path in result.paths)
              GroupAttachment(
                result.kind == 'img' ? 'image' : result.kind,
                path,
                p.basename(path),
              ),
          ]),
        );
      }
      return;
    }
    final kind = await showChatAttachmentMenu(anchor);
    if (kind != null && mounted) await _pickAttachment(kind);
  }

  Future<void> _pickAttachment(String kind) async {
    if (_busy) return;
    try {
      final picked = <GroupAttachment>[];
      if (kind == 'camera') {
        final image = await ImagePicker().pickImage(source: ImageSource.camera);
        if (image != null)
          picked.add(GroupAttachment('image', image.path, image.name));
      } else if (kind == 'img') {
        if (!await AppPermissions.photos(context, feature: '选择图片')) return;
        final images = await ImagePicker().pickMultiImage();
        for (final image in images) {
          picked.add(GroupAttachment('image', image.path, image.name));
        }
      } else if (kind == 'file' || kind == 'video') {
        final result = await FilePicker.platform.pickFiles(
          type: kind == 'video' ? FileType.video : FileType.any,
          allowMultiple: true,
        );
        for (final file in result?.files ?? <PlatformFile>[]) {
          if (file.path case final path?) {
            final mediaKind = isChatStillImage(path)
                ? 'image'
                : isVideoAttachment(path)
                ? 'video'
                : kind;
            picked.add(GroupAttachment(mediaKind, path, file.name));
          }
        }
      }
      if (!mounted || _busy || picked.isEmpty) return;
      setState(() {
        _pending.addAll(picked);
      });
    } catch (_) {
      if (mounted) _notice('无法添加附件');
    }
  }

  Future<void> _run({
    required String text,
    bool voice = false,
    AudioRecognition? voiceRecognition,
    List<GroupAttachment> pending = const [],
  }) async {
    final mentions = voice
        ? const <GroupMention>[]
        : _mentionRoster.parse(text);
    final stopRequested = _isStop(text, mentions);
    if (_turnDone != null) {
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
    if (_busy || _loading || _loadFailed || _moreLoading || _group.disabled) {
      return;
    }
    final token = AICancellationToken();
    final done = Completer<void>();
    _turnDone = done;
    setState(() => _request = token);
    try {
      await _proactiveService.beginManual(_group.id);
      token.throwIfCancelled();
      final bots = await _botRows();
      token.throwIfCancelled();
      if (!mounted) return;
      setState(() => _bots = bots);
      final members = _members;
      final addressed = resolveGroupMentionTargets(mentions, members);
      final hasMentions = mentions.isNotEmpty;
      final first = hasMentions
          ? addressed
          : [
              if (GroupTurn(members).first(
                    previous: await _store.lastSpeaker(_group.id),
                    text: text,
                    last: _messages.lastOrNull,
                  )
                  case final speaker?)
                speaker,
            ];
      token.throwIfCancelled();
      final attachments =
          <({GroupAttachment media, AudioRecognition? audio})>[];
      final mediaBatch = pending.isEmpty
          ? null
          : '${DateTime.now().microsecondsSinceEpoch}';
      final recognitionBot = first.firstOrNull;
      for (final item in pending) {
        token.throwIfCancelled();
        final isAudio = item.kind == 'file' && isChatAudioFile(item.path);
        final audio = !isAudio || recognitionBot == null || stopRequested
            ? null
            : await AIManager().recognizeAudio(
                botId: recognitionBot.id,
                audioPath: item.path,
                cancellationToken: token,
              );
        if (isAudio && audio == null && !stopRequested && mounted) {
          _notice('未能识别音频，请检查发言机器人的听觉或 STT 模型');
        }
        token.throwIfCancelled();
        final live =
            item.kind == 'image' &&
            await ChatMotionPhoto.inspect(item.path) != null;
        final media = await saveGroupAttachment(
          _group.id,
          isAudio
              ? 'audio'
              : live
              ? chatLivePhotoType
              : item.kind,
          item.path,
          item.name,
          batch: mediaBatch,
        );
        attachments.add((media: media, audio: audio));
      }
      token.throwIfCancelled();
      // Put the caption on the final attachment so explicit @ mentions still
      // point to the latest user entry, with all files visible in that turn.
      for (final item in attachments.take(
        attachments.isEmpty ? 0 : attachments.length - 1,
      )) {
        await _append(
          GroupMessage(
            null,
            _userName,
            '',
            DateTime.now().millisecondsSinceEpoch,
            attachment: item.media,
            audioRecognition: item.audio,
          ),
        );
      }
      await _append(
        GroupMessage(
          null,
          _userName,
          text,
          DateTime.now().millisecondsSinceEpoch,
          mentions: mentions,
          attachment: attachments.lastOrNull?.media,
          audioRecognition: voiceRecognition ?? attachments.lastOrNull?.audio,
        ),
      );
      if (mounted && !voice) {
        setState(() => _pending.removeWhere(pending.contains));
        if (_input.text.trim() == text) _input.clear();
      }
      token.throwIfCancelled();
      if (stopRequested) return;
      if (first.isEmpty) {
        _notice(hasMentions ? '点名的机器人已不可用' : '群里没有可发言的机器人');
        return;
      }
      var initialRound = true;
      await runGroupRounds(
        first: first,
        isCancelled: () => token.isCancelled,
        prepare: (round) async {
          if (mounted)
            setState(() => _speaking = round.map((m) => m.name).join('、'));
          final current = await _store.get(_group.id);
          if (current == null || current.disabled) {
            token.cancel();
            return const <Future<GroupSpeakerReply> Function()>[];
          }
          final currentMediaBatch = initialRound ? mediaBatch : null;
          initialRound = false;
          return Future.wait([
            for (final member in round)
              prepareGroupSpeaker(
                _store,
                current,
                member,
                members,
                bots[member.id]!,
                token,
                voice: voice,
                addressed: hasMentions,
                canHandoff: current.canHandoff && !hasMentions,
                currentMediaBatch: currentMediaBatch,
              ),
          ]);
        },
        deliver: (member, result) => deliverGroupReply(
          _group.id,
          member,
          result,
          token,
          _append,
          speak: voice ? (text) => _speak(member, text, token) : null,
          onBadAttachment: () {
            if (mounted) _notice('${member.name}的附件不可用');
          },
        ),
        allowHandoff: () => _store.takeHandoffRound(_group.id),
        onError: (member, error) {
          if (!mounted || token.isCancelled) return;
          final detail = switch (error) {
            TimeoutException() => '请求超时',
            FormatException() => '没有返回有效的群聊消息',
            _ => error.toString(),
          };
          _notice('${member.name}未能回复：$detail');
        },
      );
    } on AICancelledException {
      // Already-delivered messages remain in this group.
    } catch (_) {
      if (mounted && !token.isCancelled) _notice('群聊请求失败，请重试');
    } finally {
      if (mounted) {
        try {
          final messages = await _store.history(_group.id, limit: _limit);
          if (mounted) setState(() => _messages = messages);
        } catch (_) {
          // The group may have been removed.
        }
      }
      _turnDone = null;
      _proactiveService.endManual(_group.id);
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
    AudioRecognition? recognition;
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
        final hearing = await DBManager().getKV(hearingEnabledKey) != 'false';
        if (!mounted || generation != _voiceGeneration) return;
        final recognizer = _members
            .where(
              (m) => audioRecognitionModelId(
                _bots[m.id],
                hearing: hearing,
              ).isNotEmpty,
            )
            .firstOrNull;
        if (recognizer == null) {
          _notice('请先为至少一位群成员配置语音识别模型');
          return;
        }
        final token = AICancellationToken();
        setState(() => _request = token);
        try {
          recognition = await AIManager().recognizeAudio(
            botId: recognizer.id,
            audioPath: path,
            cancellationToken: token,
          );
          if (mounted && !token.isCancelled && recognition == null) {
            _notice('没识别到语音，可以重试或退出语音发送文字');
          }
          if (token.isCancelled) recognition = null;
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
    if (mounted && generation == _voiceGeneration && recognition != null) {
      await _run(
        text: recognition.transcript,
        voice: true,
        voiceRecognition: recognition,
      );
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
    _proactiveService.status.removeListener(_onProactiveStatus);
    unawaited(_groupMessages?.cancel());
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

  void _insertMention() {
    final text = _input.text;
    final selection = _input.selection;
    final start = selection.isValid ? selection.start : text.length;
    final end = selection.isValid ? selection.end : text.length;
    final prefix = start == 0 || RegExp(r'\s').hasMatch(text[start - 1])
        ? '@'
        : ' @';
    _input.value = TextEditingValue(
      text: text.replaceRange(start, end, prefix),
      selection: TextSelection.collapsed(offset: start + prefix.length),
    );
    _inputFocus.requestFocus();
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
      return Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Material(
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
                    title: Text(
                      label,
                      style: TextStyle(color: theme.textStrong),
                    ),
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
        ),
      );
    },
  );

  Widget _groupMediaStack(ChatMediaRow row) {
    final items = [
      for (final index in row.indexes)
        if (_messages[index].attachment case final media?)
          ChatStackMedia(
            id: _messages[index].id.toString(),
            path: media.path,
            isVideo: media.kind == 'video',
            isLivePhoto: media.kind == chatLivePhotoType,
          ),
    ];
    void expand() => setState(() => _expandedMediaGroups.add(row.groupId!));
    return ChatMediaStack(
      key: ValueKey(row.groupId),
      items: items,
      onExpand: expand,
      onLongPress: (_) => expand(),
      onOpen: (index) {
        final media = items[index];
        if (media.isLivePhoto) {
          playChatMotionPhoto(context, media.path);
        } else if (media.isVideo) {
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => ChatVideoPlayerPage(path: media.path),
            ),
          );
        } else {
          previewChatImage(context, media.path);
        }
      },
    );
  }

  Widget _bubble(
    GroupMessage m,
    GroupMessage? previous, {
    ChatMediaRow? mediaGroup,
  }) {
    final theme = TideTheme.of(context);
    final look = theme.chatLook;
    final isUser = m.isUser;
    final showAvatar =
        !isUser ||
        (look.avatarVisibility.resolve(_showAvatar) &&
            previous?.isUser != true);
    final name = isUser
        ? _userName
        : _bots[m.senderId]?['name']?.toString() ?? m.senderName;
    final urls = <String>{
      if (_showSources)
        for (final source in m.sources)
          if (Uri.tryParse(source['url'] ?? '') case final uri?)
            if (const {'https', 'http'}.contains(uri.scheme) &&
                uri.host.isNotEmpty)
              uri.toString(),
    };
    final senderLabel = Padding(
      padding: const EdgeInsets.only(left: 3, bottom: 4),
      child: WallpaperText(
        name,
        style: TextStyle(color: theme.onBackgroundStrong, fontSize: 12),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: isUser
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      children: [
        if (mediaGroup != null)
          _groupMediaStack(mediaGroup)
        else if (m.attachment case final media?)
          switch (media.kind) {
            'video' => ChatVideoCard(path: media.path),
            'file' || 'audio' => ChatFileBubble(
              documentName: media.name,
              isUser: isUser,
              onTap: () => openChatAttachment(media.path),
            ),
            _ => ChatPhotoMessage(
              path: media.path,
              sticker: media.kind == 'sticker',
              livePhoto: media.kind == chatLivePhotoType,
              hasText: m.text.isNotEmpty,
            ),
          },
        if (m.cardJson case final card?)
          ChatPluginMessageCard(
            encoded: card,
            onFillPrompt: (prompt) {
              final draft = _input.text;
              final text = draft.isEmpty ? prompt : '$draft\n$prompt';
              _input.value = TextEditingValue(
                text: text,
                selection: TextSelection.collapsed(offset: text.length),
              );
              _inputFocus.requestFocus();
            },
          )
        else if (m.text.isNotEmpty)
          ChatMessageText(
            text: m.text,
            outgoing: isUser,
            dimParentheticals: _dimParentheticals,
            excludedUrls: urls,
            decorate: m.mentions.isEmpty
                ? null
                : (text, style) {
                    final start = m.text.indexOf(text);
                    if (start < 0) return null;
                    final local = [
                      for (final mention in m.mentions)
                        if (mention.start >= start &&
                            mention.end <= start + text.length)
                          GroupMention(
                            mention.start - start,
                            mention.end - start,
                            mention.memberId,
                          ),
                    ];
                    return local.isEmpty
                        ? null
                        : _mentionSpan(context, text, local, style: style);
                  },
          ),
        if (m.audioRecognition case final audio?
            when m.attachment?.kind == 'audio' && audio.transcript.isNotEmpty)
          ChatMessageText(
            text: audio.transcript,
            outgoing: isUser,
            dimParentheticals: _dimParentheticals,
          ),
        if (m.attachment == null &&
            m.text.isEmpty &&
            m.audioRecognition?.cues?.sound.isNotEmpty == true)
          WallpaperText(
            '语音消息（无文字转写）',
            style: TextStyle(color: theme.textWeak, fontSize: 12),
            secondary: true,
          ),
        for (final url in urls.take(1))
          ChatLinkPreviewCard(
            key: ValueKey(url),
            url: url,
            isUser: isUser,
            isSearchSource: true,
          ),
        if (_showTime && m.attachment?.kind != 'sticker')
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: WallpaperText(
              fmtTime(m.time),
              secondary: true,
              style: TextStyle(
                fontSize: 10,
                color: theme.textFaint,
                fontFamily: 'TideFont',
              ),
            ),
          ),
      ],
    );
    Widget message = ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: chatLookMessageWidth(
          look,
          MediaQuery.sizeOf(context).width,
          avatarSideWidth: showAvatar ? chatLookAvatarSideWidth(look) : 0,
        ),
      ),
      child: content,
    );
    if (theme.isTelegram &&
        m.cardJson == null &&
        m.text.isNotEmpty &&
        m.attachment == null) {
      // Telegram paints its own bubble around text, unlike the other themes.
      message = TelegramBubble(isUser: isUser, child: message);
    }
    if (!isUser) {
      message = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [senderLabel, message],
      );
    }
    if (showAvatar) {
      final path = isUser
          ? _userAvatar
          : _bots[m.senderId]?['avatar']?.toString();
      if (theme.usesMessagingLayout) {
        final avatar = SkyTideAvatar(
          name: name,
          path: path,
          size: 36,
          radius: theme.isWechat ? 5 : 18,
        );
        final body = Flexible(child: message);
        const gap = SizedBox(width: 8);
        message = Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: isUser ? [body, gap, avatar] : [avatar, gap, body],
        );
      } else {
        message = SkyTideChatMessageAvatar(
          name: name,
          path: path,
          outgoing: isUser,
          child: message,
        );
      }
    }
    final inset = theme.usesMessagingLayout
        ? 12.0
        : look.size(ChatLookMetric.sideInset);
    return Padding(
      key: ValueKey(m.id),
      padding: EdgeInsets.fromLTRB(
        inset,
        0,
        inset,
        look.size(ChatLookMetric.bubbleGap),
      ),
      child: Align(
        alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
        child: message,
      ),
    );
  }

  Future<void> _settings() async {
    _inputFocus.unfocus();
    final dissolved = await Navigator.push<bool>(
      context,
      _route(_GroupSettingsPage(group: _group)),
    );
    if (!mounted) return;
    if (dissolved == true) {
      Navigator.pop(context);
      return;
    }
    setState(() => _loading = true);
    await _load();
  }

  void _startVoice() {
    closeEmojiPanel();
    _inputFocus.unfocus();
    setState(() => _voiceMode = true);
  }

  void _send() {
    final text = _input.text.trim();
    if (text.isNotEmpty || _pending.isNotEmpty) {
      closeEmojiPanel();
      unawaited(_run(text: text, pending: List.of(_pending)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = TideTheme.of(context);
    final rows = buildMediaRows(
      _messages,
      batchKey: (m) => m.isUser ? m.attachment?.batch : null,
      isMedia: (m) => const {
        'image',
        'video',
        chatLivePhotoType,
      }.contains(m.attachment?.kind),
      expandedGroups: _expandedMediaGroups,
    );
    final speaking = _speaking ?? _proactiveService.speakerFor(_group.id);
    final ready = !_loading && !_loadFailed && !_busy && !_moreLoading;
    final floating =
        usesFloatingSkyTideChatHeader(theme) || theme.isQq || theme.isTelegram;
    final configuredColor =
        theme.chatLook.color(ChatLookColor.header) ??
        tideAppearanceFill(context, 'chat.header');
    final fallbackColor = configuredColor ?? theme.surfaceVariant;
    final customBackground = _localBackground;
    final inheritedBackground = _group.background != '';
    final headerBackground =
        customBackground ??
        (inheritedBackground && theme.hasGlobalBackground
            ? theme.globalBackground
            : null);
    final sample =
        configuredColor == null &&
            headerBackground != null &&
            !theme.usesMessagingLayout
        ? _headerSample(headerBackground)
        : null;
    Widget roomHeader(Color color) => GroupRoomHeader(
      title: _group.name,
      avatar: _group.avatar,
      subtitle: speaking != null
          ? '$speaking 正在输入中…'
          : _voiceMode
          ? '群语音'
          : null,
      background: color,
      onCall: ready && !_voiceMode && !_group.disabled && _members.isNotEmpty
          ? _startVoice
          : null,
      onSettings: ready && !_voiceMode ? _settings : null,
    );
    final header = sample == null
        ? roomHeader(fallbackColor)
        : FutureBuilder<Color?>(
            future: sample,
            builder: (context, snapshot) =>
                roomHeader(snapshot.data ?? fallbackColor),
          );
    return PopScope(
      canPop: !_emojiOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _request?.cancel();
        } else if (_emojiOpen) {
          closeEmojiPanel();
        }
      },
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: ChatRoomWallpaperScope(
          path: customBackground,
          inheritGlobal: inheritedBackground,
          child: Stack(
            children: [
              Positioned.fill(
                child: ChatRoomWallpaper(
                  path: customBackground,
                  inheritGlobal: inheritedBackground,
                ),
              ),
              Column(
                children: [
                  if (!floating) header,
                  Expanded(
                    child: _loading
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
                            child: WallpaperText(
                              '发条消息，开始群聊。',
                              style: TextStyle(color: theme.onBackgroundStrong),
                            ),
                          )
                        : ListView.builder(
                            controller: _scroll,
                            reverse: true,
                            padding: EdgeInsets.only(
                              top: floating ? _headerHeight + 8 : 8,
                              bottom: 6,
                            ),
                            itemCount:
                                rows.length +
                                (_messages.length >= _limit ? 1 : 0),
                            itemBuilder: (_, i) {
                              final index = rows.length - i - 1;
                              return index < 0
                                  ? Center(
                                      child: TextButton(
                                        onPressed: ready ? _older : null,
                                        child: const Text('加载更早的消息'),
                                      ),
                                    )
                                  : _bubble(
                                      _messages[rows[index].indexes.last],
                                      rows[index].firstIndex > 0
                                          ? _messages[rows[index].firstIndex -
                                                1]
                                          : null,
                                      mediaGroup: rows[index].isGroup
                                          ? rows[index]
                                          : null,
                                    );
                            },
                          ),
                  ),
                  if (!_loading && !_loadFailed)
                    if (_group.disabled)
                      SafeArea(
                        top: false,
                        minimum: const EdgeInsets.all(16),
                        child: Center(
                          child: WallpaperText(
                            '群聊已禁用，可长按群聊卡片重新启用',
                            style: TextStyle(color: theme.textWeak),
                            secondary: true,
                          ),
                        ),
                      )
                    else
                      _composer(ready),
                ],
              ),
              if (floating)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: ThemeMeasuredSize(
                    onChange: (size) {
                      if (mounted && (_headerHeight - size.height).abs() > .5) {
                        setState(() => _headerHeight = size.height);
                      }
                    },
                    child: header,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  double _headerHeight = 0;
  ({String path, Size viewport, double centerY})? _headerSampleKey;
  Future<Color?>? _headerSampleFuture;

  Future<Color?>? _headerSample(String path) {
    final key = (
      path: path,
      viewport: MediaQuery.sizeOf(context),
      centerY: MediaQuery.paddingOf(context).top + 26,
    );
    if (key != _headerSampleKey) {
      _headerSampleKey = key;
      _headerSampleFuture = sampleChatHeaderColor(
        path,
        viewport: key.viewport,
        toolbarCenterY: key.centerY,
      );
    }
    return _headerSampleFuture;
  }

  Widget _composer(bool ready) {
    final currentRequest = _request ?? _proactiveService.tokenFor(_group.id);
    final busy = currentRequest != null;
    final toolbar = !_voiceMode || busy
        ? _GroupComposerToolbar(
            group: _group,
            showMention: !_voiceMode,
            onMention: _members.isEmpty ? null : _insertMention,
            request: currentRequest,
            onStop: currentRequest == null || currentRequest.isCancelled
                ? null
                : () {
                    currentRequest.cancel();
                    setState(() {});
                  },
          )
        : null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!_voiceMode)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: _mentionPicker(),
          ),
        if (toolbar != null) toolbar,
        if (_voiceMode)
          SafeArea(
            top: false,
            minimum: const EdgeInsets.fromLTRB(12, 0, 12, 10),
            child: Row(
              children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: !_audioBusy && !busy && !_moreLoading
                        ? _voiceButton
                        : null,
                    icon: Icon(
                      _recording ? Icons.stop_rounded : Icons.mic_rounded,
                    ),
                    label: Text(_recording ? '结束录音并发送' : '开始录音'),
                  ),
                ),
                _action(context, Icons.call_end_rounded, '结束群语音', _endVoice),
              ],
            ),
          )
        else
          ListenableBuilder(
            listenable: _input,
            builder: (context, _) => ConversationComposer(
              controller: _input,
              focusNode: _inputFocus,
              hasContent: _input.text.trim().isNotEmpty || _pending.isNotEmpty,
              onSend: ready || (_turnDone != null && !_interrupting)
                  ? _send
                  : null,
              onAddAttachment: ready ? _openAttachmentMenu : null,
              showEmojiPanel: _emojiOpen,
              emojiPanelMounted: _emojiOpen,
              onToggleEmoji: ready ? _toggleEmoji : null,
              onRecord: ready && _members.isNotEmpty ? _startVoice : null,
              onPickSource: ready ? _pickAttachment : null,
              previews: [
                if (_pending.any((item) => item.kind != 'sticker'))
                  Padding(
                    padding: const EdgeInsets.fromLTRB(6, 4, 6, 6),
                    child: ChatAttachmentPreview(
                      images: [
                        for (final item in _pending)
                          if (item.kind == 'image') item.path,
                      ],
                      files: [
                        for (final item in _pending)
                          if (item.kind == 'file' || item.kind == 'video')
                            item.path,
                      ],
                      onRemove: (path) => setState(
                        () => _pending.removeWhere((item) => item.path == path),
                      ),
                    ),
                  ),
                for (final item in _pending)
                  if (item.kind == 'sticker')
                    Padding(
                      padding: const EdgeInsets.fromLTRB(6, 4, 6, 6),
                      child: ChatExpressionPreview(
                        path: item.path,
                        onRemove: () => setState(() => _pending.remove(item)),
                      ),
                    ),
              ],
            ),
          ),
        if (!_voiceMode && _emojiOpen)
          SizedBox(
            height: chatEmojiPanelHeightFor(context),
            child: buildEmojiPanel(TideTheme.of(context)),
          ),
      ],
    );
  }
}

class _GroupComposerToolbar extends StatelessWidget {
  const _GroupComposerToolbar({
    required this.group,
    required this.showMention,
    required this.onMention,
    required this.request,
    required this.onStop,
  });

  final GroupChat group;
  final bool showMention;
  final VoidCallback? onMention, onStop;
  final AICancellationToken? request;

  @override
  Widget build(BuildContext context) {
    final theme = TideTheme.of(context);
    final active = request;
    return ChatPluginToolbar(
      target: (botId: null, groupId: group.id),
      showPlugins: showMention && !group.disabled,
      groupMemberIds: group.memberIds,
      leading: showMention
          ? _chip(
              label: '提及机器人',
              text: '提及机器人',
              icon: Icons.alternate_email_rounded,
              onTap: onMention,
              accent: theme.primary,
              fill: theme.surface,
            )
          : null,
      trailing: active == null
          ? null
          : _chip(
              label: '停止回复',
              text: active.isCancelled ? '正在停止…' : '停止回复',
              icon: Icons.stop_rounded,
              onTap: onStop,
              accent: Theme.of(context).colorScheme.error,
              fill: theme.surface,
            ),
    );
  }

  Widget _chip({
    required String label,
    required String text,
    required IconData icon,
    required Color accent,
    required Color fill,
    required VoidCallback? onTap,
  }) {
    final background = Color.alphaBlend(accent.withValues(alpha: .12), fill);
    final foreground = wallpaperForeground(accent, background);
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: TideGlassIsland(
        compact: true,
        accent: accent,
        onPressed: onTap,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 17, color: foreground),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                text,
                style: TextStyle(
                  color: foreground,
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
