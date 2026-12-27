import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'chat_shared_media.dart';
import 'db.dart';
import 'global_notice.dart';
import 'qq_theme_widgets.dart';
import 'telegram_theme_widgets.dart';
import 'theme.dart';
import 'android_selection_menu.dart';
import 'tide_button_feedback.dart';

const double chatEmojiPanelHeight = 286;

double chatEmojiPanelHeightFor(BuildContext context) =>
    TideTheme.of(context).isQq
    ? (MediaQuery.sizeOf(context).height * .42).clamp(240.0, 380.0)
    : chatEmojiPanelHeight;

class ChatEmojiAsset {
  final String asset;
  final String category;
  final String name;
  final String glyph;
  final int order;

  const ChatEmojiAsset({
    required this.asset,
    required this.category,
    required this.name,
    required this.glyph,
    required this.order,
  });
}

final _emojiCategoryIcons = <String, (IconData, String)>{
  'smileys': (Icons.emoji_emotions_outlined, '笑脸和情绪'),
  'people': (Icons.accessibility_new_rounded, '人物和肢体'),
  'nature': (Icons.pets_outlined, '动物和自然'),
  'food': (Icons.restaurant_outlined, '食物和饮料'),
  'travel': (Icons.directions_car_outlined, '旅行和地点'),
  'activity': (Icons.sports_basketball_outlined, '活动'),
  'objects': (Icons.lightbulb_outline_rounded, '物品'),
  'symbols': (Icons.tag_rounded, '符号'),
};

mixin ChatEmojiPanel<T extends StatefulWidget> on State<T> {
  TextEditingController get emojiInput;
  FocusNode get emojiFocus;
  void closeEmojiPanel();
  void selectChatEmoji(ChatEmojiAsset emoji);
  void selectChatSticker(Map<String, dynamic> sticker);
  Future<void> preloadChatEmoji() async {
    await Future.wait([
      loadEmojiCatalog(),
      if (!_stickersLoaded) loadStickers(),
    ]);
  }

  String _telegramEmojiSearch = '';
  int _emojiTab = 0;
  String _emojiCategory = 'smileys';
  bool _emojiCatalogLoading = false;
  List<ChatEmojiAsset> _emojiCatalog = const <ChatEmojiAsset>[];
  List<Map<String, dynamic>> _stickers = const <Map<String, dynamic>>[];
  final Map<String, String> _emojiNamesByGlyph = <String, String>{};
  bool _stickersLoaded = false;

  Future<void> loadEmojiCatalog() async {
    if (_emojiCatalogLoading || _emojiCatalog.isNotEmpty) return;
    setState(() => _emojiCatalogLoading = true);
    try {
      final raw = await rootBundle.loadString('assets/emojitwo/emoji.json');
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final chineseNames =
          jsonDecode(
                await rootBundle.loadString('assets/emojitwo/zh_names.json'),
              )
              as Map<String, dynamic>;
      final categories = Map<String, String>.from(
        jsonDecode(
              await rootBundle.loadString('assets/emojitwo/categories.json'),
            )
            as Map,
      );
      final catalog = <ChatEmojiAsset>[];
      data.forEach((code, value) {
        final entry = value as Map<String, dynamic>;
        final category =
            categories[code] ?? entry['category']?.toString() ?? '';
        if (!_emojiCategoryIcons.containsKey(category)) return;
        final asset = 'assets/emojitwo/$code.png';
        final codePoints = (entry['code_points'] as Map?)
            ?.cast<String, dynamic>();
        final baseCode = codePoints?['base']?.toString() ?? code;
        final glyph = String.fromCharCodes(
          baseCode
              .split('-')
              .map((part) => int.tryParse(part, radix: 16) ?? 0)
              .where((point) => point > 0),
        );
        final name = chineseNames[code]?.toString().trim() ?? '';
        if (name.isEmpty) throw FormatException('表情缺少中文名称：$code');
        if (glyph.isNotEmpty) _emojiNamesByGlyph[glyph] = name;
        catalog.add(
          ChatEmojiAsset(
            asset: asset,
            category: category,
            name: name,
            glyph: glyph,
            order:
                int.tryParse(entry['emoji_order']?.toString() ?? '') ?? 99999,
          ),
        );
      });
      catalog.sort((a, b) => a.order.compareTo(b.order));
      if (mounted) setState(() => _emojiCatalog = catalog);
    } catch (error) {
      debugPrint('[emoji] catalog load failed: $error');
      if (mounted) GlobalNotice.show('表情资源加载失败');
    } finally {
      if (mounted) setState(() => _emojiCatalogLoading = false);
    }
  }

  Future<void> loadStickers() async {
    try {
      final stickers = await DBManager().queryStickers();
      if (mounted) {
        setState(() {
          _stickers = stickers;
          _stickersLoaded = true;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _stickersLoaded = true);
    }
  }

  String emojiToModelText(String text) {
    var result = text;
    final entries = _emojiNamesByGlyph.entries.toList()
      ..sort((a, b) => b.key.length.compareTo(a.key.length));
    for (final entry in entries) {
      result = result.replaceAll(entry.key, '[${entry.value}]');
    }
    return result;
  }

  final List<ChatEmojiAsset> _recentWechatEmoji = [];
  String _wechatEmojiQuery = '';
  bool _wechatEmojiSearch = false;

  void _insertWechatEmoji(ChatEmojiAsset emoji) {
    final text = emojiInput.text;
    final selection = emojiInput.selection;
    final start = selection.isValid ? selection.start : text.length;
    final end = selection.isValid ? selection.end : text.length;
    emojiInput.value = TextEditingValue(
      text: text.replaceRange(start, end, emoji.glyph),
      selection: TextSelection.collapsed(offset: start + emoji.glyph.length),
    );
    setState(() {
      _recentWechatEmoji.removeWhere((item) => item.asset == emoji.asset);
      _recentWechatEmoji.insert(0, emoji);
      final limit = TideTheme.of(context).isQq ? 14 : 8;
      while (_recentWechatEmoji.length > limit) {
        _recentWechatEmoji.removeLast();
      }
    });
  }

  void _deleteWechatEmoji() {
    final value = emojiInput.value;
    final start = value.selection.isValid
        ? value.selection.start
        : value.text.length;
    final end = value.selection.isValid
        ? value.selection.end
        : value.text.length;
    if (start == end && start == 0) return;
    final before = value.text.substring(0, start);
    final cut = start == end
        ? before.characters.skipLast(1).toString().length
        : start;
    emojiInput.value = TextEditingValue(
      text: value.text.replaceRange(cut, end, ''),
      selection: TextSelection.collapsed(offset: cut),
    );
  }

  Iterable<(String, List<ChatEmojiAsset>)> _emojiSections(
    List<ChatEmojiAsset> items,
  ) sync* {
    final groups = <String, List<ChatEmojiAsset>>{};
    for (final item in items) {
      (groups[item.category] ??= []).add(item);
    }
    for (final entry in _emojiCategoryIcons.entries) {
      final group = groups[entry.key];
      if (group != null) yield (entry.value.$2, group);
    }
  }

  Widget _wechatEmojiPicker(TideTheme theme) {
    final items = _emojiCatalog
        .where(
          (item) =>
              _wechatEmojiQuery.isEmpty ||
              item.name.contains(_wechatEmojiQuery) ||
              item.glyph.contains(_wechatEmojiQuery),
        )
        .toList();
    Widget grid(List<ChatEmojiAsset> entries) => SliverGrid.builder(
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 8,
        mainAxisSpacing: 8,
        crossAxisSpacing: 4,
      ),
      itemCount: entries.length,
      itemBuilder: (_, index) => Tooltip(
        message: entries[index].name,
        child: TideInkButton(
          onTap: () => _insertWechatEmoji(entries[index]),
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.all(5),
            child: Image.asset(
              entries[index].asset,
              cacheWidth: (32 * MediaQuery.devicePixelRatioOf(context)).ceil(),
              cacheHeight: (32 * MediaQuery.devicePixelRatioOf(context)).ceil(),
              errorBuilder: (_, error, stack) => Center(
                child: Text(
                  entries[index].glyph,
                  style: const TextStyle(fontSize: 25),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return Material(
      color: theme.wechatBar,
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 286,
          child: Column(
            children: [
              Container(
                height: 52,
                decoration: BoxDecoration(
                  color: theme.surfaceVariant,
                  border: Border(
                    bottom: BorderSide(color: theme.border, width: .5),
                  ),
                ),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: '搜索表情',
                      onPressed: () => setState(() {
                        _wechatEmojiSearch = !_wechatEmojiSearch;
                        if (!_wechatEmojiSearch) _wechatEmojiQuery = '';
                      }),
                      icon: Icon(Icons.search, color: theme.textStrong),
                    ),
                    for (final tab in [
                      (0, Icons.emoji_emotions_outlined, '所有表情'),
                      (1, Icons.favorite_border, '我的表情'),
                    ])
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 5),
                        child: IconButton(
                          tooltip: tab.$3,
                          onPressed: () => setState(() => _emojiTab = tab.$1),
                          style: IconButton.styleFrom(
                            backgroundColor: _emojiTab == tab.$1
                                ? theme.surface
                                : Colors.transparent,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                          icon: Icon(tab.$2, color: theme.textStrong),
                        ),
                      ),
                    const Spacer(),
                    IconButton(
                      tooltip: '切换键盘',
                      onPressed: () {
                        closeEmojiPanel();
                        emojiFocus.requestFocus();
                      },
                      icon: Icon(
                        Icons.keyboard_outlined,
                        color: theme.textStrong,
                      ),
                    ),
                  ],
                ),
              ),
              if (_wechatEmojiSearch)
                SizedBox(
                  height: 40,
                  child: TextField(
                    onChanged: (value) =>
                        setState(() => _wechatEmojiQuery = value.trim()),
                    decoration: const InputDecoration(
                      hintText: '搜索表情名称',
                      prefixIcon: Icon(Icons.search),
                      contentPadding: EdgeInsets.symmetric(horizontal: 12),
                      border: InputBorder.none,
                    ),
                  ),
                ),
              Expanded(
                child: _emojiTab == 1
                    ? !_stickersLoaded
                          ? Center(
                              child: CircularProgressIndicator(
                                color: theme.primary,
                              ),
                            )
                          : _stickers.isEmpty
                          ? const Center(child: Text('暂无我的表情'))
                          : GridView.builder(
                              padding: const EdgeInsets.all(12),
                              gridDelegate:
                                  const SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: 5,
                                    mainAxisSpacing: 10,
                                    crossAxisSpacing: 10,
                                  ),
                              itemCount: _stickers.length,
                              itemBuilder: (_, index) => TideInkButton(
                                onTap: () =>
                                    selectChatSticker(_stickers[index]),
                                child: chatStickerPreview(
                                  _stickers[index]['file_path']?.toString() ??
                                      '',
                                  fit: BoxFit.contain,
                                ),
                              ),
                            )
                    : _emojiCatalogLoading
                    ? Center(
                        child: CircularProgressIndicator(color: theme.primary),
                      )
                    : Stack(
                        children: [
                          CustomScrollView(
                            slivers: [
                              SliverPadding(
                                padding: const EdgeInsets.fromLTRB(
                                  12,
                                  10,
                                  12,
                                  0,
                                ),
                                sliver: SliverToBoxAdapter(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Center(
                                        child: Container(
                                          width: 38,
                                          height: 4,
                                          margin: const EdgeInsets.only(
                                            bottom: 12,
                                          ),
                                          decoration: BoxDecoration(
                                            color: theme.border,
                                            borderRadius: BorderRadius.circular(
                                              4,
                                            ),
                                          ),
                                        ),
                                      ),
                                      if (_recentWechatEmoji.isNotEmpty &&
                                          _wechatEmojiQuery.isEmpty)
                                        Text(
                                          '最近使用',
                                          style: TextStyle(
                                            color: theme.textWeak,
                                            fontSize: 14,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                              if (_recentWechatEmoji.isNotEmpty &&
                                  _wechatEmojiQuery.isEmpty)
                                SliverPadding(
                                  padding: const EdgeInsets.fromLTRB(
                                    12,
                                    10,
                                    12,
                                    12,
                                  ),
                                  sliver: grid(_recentWechatEmoji),
                                ),
                              if (items.isEmpty)
                                const SliverToBoxAdapter(
                                  child: Padding(
                                    padding: EdgeInsets.all(16),
                                    child: Text('没有匹配的表情'),
                                  ),
                                )
                              else
                                for (final section
                                    in _wechatEmojiQuery.isEmpty
                                        ? _emojiSections(items)
                                        : [('搜索结果', items)]) ...[
                                  SliverToBoxAdapter(
                                    child: Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        12,
                                        4,
                                        12,
                                        10,
                                      ),
                                      child: Text(
                                        section.$1,
                                        style: TextStyle(
                                          color: theme.textWeak,
                                          fontSize: 14,
                                        ),
                                      ),
                                    ),
                                  ),
                                  SliverPadding(
                                    padding: const EdgeInsets.fromLTRB(
                                      12,
                                      0,
                                      12,
                                      12,
                                    ),
                                    sliver: grid(section.$2),
                                  ),
                                ],
                              const SliverToBoxAdapter(
                                child: SizedBox(height: 44),
                              ),
                            ],
                          ),
                          Positioned(
                            right: 12,
                            bottom: 8,
                            child: IconButton.filled(
                              tooltip: '删除',
                              onPressed: _deleteWechatEmoji,
                              style: IconButton.styleFrom(
                                backgroundColor: theme.surface,
                                foregroundColor: theme.textWeak,
                                minimumSize: const Size(54, 40),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                              ),
                              icon: const Icon(Icons.backspace_outlined),
                            ),
                          ),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _qqEmojiPicker(TideTheme theme) {
    final query = _wechatEmojiQuery;
    final items = _emojiCatalog
        .where(
          (e) =>
              query.isEmpty ||
              e.name.contains(query) ||
              e.glyph.contains(query),
        )
        .toList(growable: false);
    Widget heading(String title) => SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Text(
          title,
          style: TextStyle(color: theme.textStrong, fontSize: 13),
        ),
      ),
    );
    Widget grid(List<ChatEmojiAsset> entries) => SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      sliver: SliverGrid.builder(
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 7,
          mainAxisSpacing: 4,
          crossAxisSpacing: 4,
        ),
        itemCount: entries.length,
        itemBuilder: (_, i) => Tooltip(
          message: entries[i].name,
          child: TideInkButton(
            onTap: () => _insertWechatEmoji(entries[i]),
            child: Padding(
              padding: const EdgeInsets.all(5),
              child: Image.asset(
                entries[i].asset,
                cacheWidth: (36 * MediaQuery.devicePixelRatioOf(context))
                    .ceil(),
                cacheHeight: (36 * MediaQuery.devicePixelRatioOf(context))
                    .ceil(),
                errorBuilder: (_, error, stack) => Center(
                  child: Text(
                    entries[i].glyph,
                    style: const TextStyle(fontSize: 28),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return Material(
      color: theme.isDark ? const Color(0xFF202126) : const Color(0xFFF7F7F8),
      child: SafeArea(
        top: false,
        child: Column(
          children: [
            if (_wechatEmojiSearch)
              SizedBox(
                height: 40,
                child: TextField(
                  onChanged: (value) =>
                      setState(() => _wechatEmojiQuery = value.trim()),
                  style: TextStyle(color: theme.textStrong),
                  decoration: const InputDecoration(
                    hintText: '搜索表情名称',
                    prefixIcon: Icon(Icons.search),
                    border: InputBorder.none,
                    contentPadding: EdgeInsets.symmetric(horizontal: 12),
                  ),
                ),
              ),
            Expanded(
              child: _emojiTab == 1
                  ? !_stickersLoaded
                        ? const Center(child: CircularProgressIndicator())
                        : _stickers.isEmpty
                        ? const Center(child: Text('暂无收藏表情，可在表情管理中添加'))
                        : GridView.builder(
                            padding: const EdgeInsets.all(12),
                            gridDelegate:
                                const SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 5,
                                  crossAxisSpacing: 10,
                                  mainAxisSpacing: 10,
                                ),
                            itemCount: _stickers.length,
                            itemBuilder: (_, i) => TideInkButton(
                              onTap: () => selectChatSticker(_stickers[i]),
                              child: chatStickerPreview(
                                _stickers[i]['file_path']?.toString() ?? '',
                                fit: BoxFit.contain,
                              ),
                            ),
                          )
                  : _emojiCatalogLoading
                  ? const Center(child: CircularProgressIndicator())
                  : CustomScrollView(
                      slivers: [
                        if (_recentWechatEmoji.isNotEmpty && query.isEmpty) ...[
                          heading('最近使用'),
                          grid(_recentWechatEmoji),
                        ],
                        if (query.isNotEmpty && items.isNotEmpty) ...[
                          heading('搜索结果'),
                          grid(items),
                        ] else if (query.isEmpty)
                          for (final section in _emojiSections(items)) ...[
                            heading(section.$1),
                            grid(section.$2),
                          ],
                        if (items.isEmpty)
                          const SliverFillRemaining(
                            hasScrollBody: false,
                            child: Center(child: Text('没有找到表情')),
                          ),
                        const SliverToBoxAdapter(child: SizedBox(height: 10)),
                      ],
                    ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                IconButton(
                  tooltip: '搜索表情',
                  onPressed: () => setState(() {
                    _wechatEmojiSearch = !_wechatEmojiSearch;
                    if (!_wechatEmojiSearch) _wechatEmojiQuery = '';
                  }),
                  icon: Icon(
                    Icons.search,
                    color: _wechatEmojiSearch ? qqBlue : theme.textStrong,
                  ),
                ),
                IconButton(
                  tooltip: '小黄脸表情',
                  onPressed: () => setState(() => _emojiTab = 0),
                  icon: QqIcon(
                    kind: 'smile',
                    color: _emojiTab == 0 ? qqBlue : theme.textStrong,
                  ),
                ),
                IconButton(
                  tooltip: '我的表情',
                  onPressed: () => setState(() => _emojiTab = 1),
                  icon: Icon(
                    Icons.favorite_border,
                    color: _emojiTab == 1 ? qqBlue : theme.textStrong,
                  ),
                ),
                IconButton(
                  tooltip: '删除表情',
                  onPressed: _deleteWechatEmoji,
                  icon: Icon(Icons.backspace_outlined, color: theme.textStrong),
                ),
                IconButton(
                  tooltip: '切换键盘',
                  onPressed: () {
                    closeEmojiPanel();
                    emojiFocus.requestFocus();
                  },
                  icon: Icon(Icons.keyboard_outlined, color: theme.textStrong),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget buildEmojiPanel(TideTheme theme) {
    if (theme.isTelegram) return _telegramEmojiPicker(theme);
    if (theme.isQq) return _qqEmojiPicker(theme);
    if (theme.isWechat) return _wechatEmojiPicker(theme);
    final items = _emojiCatalog
        .where((emoji) => emoji.category == _emojiCategory)
        .toList(growable: false);
    return Material(
      color: theme.surfaceVariant,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      clipBehavior: Clip.antiAlias,
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 286,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: _EmojiPanelTab(
                        selected: _emojiTab == 0,
                        icon: Icons.emoji_emotions_outlined,
                        label: 'Emoji',
                        primary: theme.primary,
                        muted: theme.iconMuted,
                        onTap: () => setState(() => _emojiTab = 0),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _EmojiPanelTab(
                        selected: _emojiTab == 1,
                        icon: Icons.sticky_note_2_outlined,
                        label: '我的表情',
                        primary: theme.primary,
                        muted: theme.iconMuted,
                        onTap: () => setState(() => _emojiTab = 1),
                      ),
                    ),
                    IconButton(
                      tooltip: '收起表情',
                      onPressed: closeEmojiPanel,
                      icon: Icon(
                        Icons.keyboard_arrow_down_rounded,
                        color: theme.iconMuted,
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: _emojiTab == 0
                    ? _emojiCatalogLoading
                          ? Center(
                              child: CircularProgressIndicator(
                                color: theme.primary,
                              ),
                            )
                          : GridView.builder(
                              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                              gridDelegate:
                                  const SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: 7,
                                    mainAxisSpacing: 8,
                                    crossAxisSpacing: 8,
                                  ),
                              itemCount: items.length,
                              itemBuilder: (_, index) {
                                final emoji = items[index];
                                return Tooltip(
                                  message: emoji.name,
                                  child: TideInkButton(
                                    borderRadius: BorderRadius.circular(6),
                                    onTap: () => selectChatEmoji(emoji),
                                    child: Text(
                                      emoji.glyph.isEmpty
                                          ? emoji.name
                                          : emoji.glyph,
                                      style: const TextStyle(fontSize: 25),
                                    ),
                                  ),
                                );
                              },
                            )
                    : !_stickersLoaded
                    ? Center(
                        child: CircularProgressIndicator(color: theme.primary),
                      )
                    : _stickers.isEmpty
                    ? Center(
                        child: Text(
                          '暂无我的表情',
                          style: TextStyle(
                            color: theme.textWeak,
                            fontFamily: 'TideFont',
                          ),
                        ),
                      )
                    : GridView.builder(
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: 5,
                              mainAxisSpacing: 8,
                              crossAxisSpacing: 8,
                            ),
                        itemCount: _stickers.length,
                        itemBuilder: (_, index) {
                          final sticker = _stickers[index];
                          final path = sticker['file_path']?.toString() ?? '';
                          return TideInkButton(
                            borderRadius: BorderRadius.circular(6),
                            onTap: () => selectChatSticker(sticker),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(6),
                              child: chatStickerPreview(
                                path,
                                fit: BoxFit.cover,
                              ),
                            ),
                          );
                        },
                      ),
              ),
              if (_emojiTab == 0)
                SizedBox(
                  height: 52,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    physics: const BouncingScrollPhysics(),
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    children: _emojiCategoryIcons.entries
                        .map((entry) {
                          final selected = _emojiCategory == entry.key;
                          return IconButton(
                            tooltip: entry.value.$2,
                            onPressed: () =>
                                setState(() => _emojiCategory = entry.key),
                            icon: Icon(
                              entry.value.$1,
                              color: selected ? theme.primary : theme.iconMuted,
                            ),
                          );
                        })
                        .toList(growable: false),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _telegramEmojiPicker(TideTheme theme) {
    final query = _telegramEmojiSearch;
    final entries = _emojiCatalog
        .where(
          (emoji) => query.isEmpty
              ? emoji.category == _emojiCategory
              : emoji.name.contains(query) || emoji.glyph.contains(query),
        )
        .toList(growable: false);
    return TelegramGlass(
      radius: 26,
      child: SizedBox(
        height: chatEmojiPanelHeight,
        child: Column(
          children: [
            SizedBox(
              height: 38,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  for (final category in _emojiCategoryIcons.entries)
                    IconButton(
                      tooltip: category.value.$2,
                      icon: Icon(
                        category.value.$1,
                        size: 22,
                        color: _emojiCategory == category.key
                            ? theme.primary
                            : theme.textWeak,
                      ),
                      onPressed: () => setState(() {
                        _emojiCategory = category.key;
                        _telegramEmojiSearch = '';
                      }),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: SizedBox(
                height: 34,
                child: TextField(
                  contextMenuBuilder: androidTextContextMenu,
                  onChanged: (value) =>
                      setState(() => _telegramEmojiSearch = value),
                  style: TextStyle(fontSize: 14, color: theme.textStrong),
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: Icon(
                      Icons.search,
                      size: 20,
                      color: theme.textWeak,
                    ),
                    hintText: '搜索表情',
                    filled: true,
                    fillColor: theme.textWeak.withValues(alpha: .08),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 7,
                    ),
                    border: OutlineInputBorder(
                      borderSide: BorderSide.none,
                      borderRadius: BorderRadius.circular(20),
                    ),
                  ),
                ),
              ),
            ),
            Expanded(
              child: _emojiTab == 1
                  ? !_stickersLoaded
                        ? Center(
                            child: CircularProgressIndicator(
                              color: theme.primary,
                            ),
                          )
                        : _stickers.isEmpty
                        ? Center(
                            child: Text(
                              '暂无我的表情',
                              style: TextStyle(color: theme.textWeak),
                            ),
                          )
                        : GridView.builder(
                            padding: const EdgeInsets.all(10),
                            gridDelegate:
                                const SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 4,
                                ),
                            itemCount: _stickers.length,
                            itemBuilder: (_, i) {
                              final sticker = _stickers[i];
                              return TideInkButton(
                                onTap: () => selectChatSticker(sticker),
                                child: Padding(
                                  padding: const EdgeInsets.all(6),
                                  child: chatStickerPreview(
                                    sticker['file_path']?.toString() ?? '',
                                    fit: BoxFit.contain,
                                  ),
                                ),
                              );
                            },
                          )
                  : _emojiCatalogLoading
                  ? Center(
                      child: CircularProgressIndicator(color: theme.primary),
                    )
                  : GridView.builder(
                      padding: const EdgeInsets.all(8),
                      gridDelegate:
                          const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 45,
                          ),
                      key: ValueKey((_emojiCategory, query.isNotEmpty)),
                      itemCount: entries.length,
                      itemBuilder: (_, i) {
                        final emoji = entries[i];
                        return TideInkButton(
                          onTap: () => _insertWechatEmoji(emoji),
                          child: Padding(
                            padding: const EdgeInsets.all(5),
                            child: Image.asset(emoji.asset),
                          ),
                        );
                      },
                    ),
            ),
            SafeArea(
              top: false,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (final tab in ['表情符号', '贴纸'].indexed)
                    TextButton(
                      onPressed: () {
                        setState(() => _emojiTab = tab.$1);
                        if (tab.$1 == 1) loadStickers();
                      },
                      child: Text(
                        tab.$2,
                        style: TextStyle(
                          color: _emojiTab == tab.$1
                              ? theme.primary
                              : theme.textWeak,
                        ),
                      ),
                    ),
                  IconButton(
                    tooltip: '删除',
                    onPressed: _deleteWechatEmoji,
                    icon: Icon(Icons.backspace_outlined, color: theme.textWeak),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmojiPanelTab extends StatelessWidget {
  const _EmojiPanelTab({
    required this.selected,
    required this.icon,
    required this.label,
    required this.primary,
    required this.muted,
    required this.onTap,
  });

  final bool selected;
  final IconData icon;
  final String label;
  final Color primary;
  final Color muted;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: selected ? primary.withValues(alpha: .14) : Colors.transparent,
    borderRadius: BorderRadius.circular(8),
    child: TideInkButton(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        height: 40,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 18, color: selected ? primary : muted),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                color: selected ? primary : muted,
                fontSize: 13,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                fontFamily: 'TideFont',
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
