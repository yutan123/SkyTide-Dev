import 'dart:convert';

import 'ui_components.dart';
import 'package:flutter/material.dart';

import 'chat_look.dart';
import 'chat_look_widgets.dart';
import 'code_card.dart';
import 'link_preview_cards.dart';
import 'link_preview_models.dart';
import 'link_preview_service.dart';
import 'qq_theme_widgets.dart';
import 'telegram_stamped_text.dart';
import 'theme.dart';
import 'tide_appearance_surface.dart';
import 'wechat_theme_widgets.dart';

typedef ChatTextDecoration = TextSpan? Function(String text, TextStyle style);

/// Shared text, rich cards and bubble styling for private and group chat.
class ChatMessageText extends StatelessWidget {
  const ChatMessageText({
    super.key,
    required this.text,
    required this.outgoing,
    this.dimParentheticals = true,
    this.stamp,
    this.excludedUrls = const {},
    this.decorate,
  });
  final String text;
  final bool outgoing, dimParentheticals;
  final Widget? stamp;
  final Set<String> excludedUrls;
  final ChatTextDecoration? decorate;

  @override
  Widget build(BuildContext context) {
    final renderer = _ChatTextRenderer(context, dimParentheticals, decorate);
    final isUser = outgoing;
    final urls = LinkPreviewService.extractUrls(
      text,
    ).where((url) => !excludedUrls.contains(Uri.parse(url).toString()));

    if (urls.isEmpty) {
      // 没有链接，直接渲染普通文本
      return renderer._parseText(text, isUser, stamp: stamp);
    }

    // 卡片补充预览，消息气泡完整保留分享原文和链接。
    return Column(
      crossAxisAlignment: isUser
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      children: [
        // 显示所有链接预览卡片
        for (final url in urls)
          ChatLinkPreviewCard(key: ValueKey(url), url: url, isUser: isUser),
        renderer._parseText(text, isUser, stamp: stamp),
      ],
    );
  }
}

class _ChatTextRenderer {
  const _ChatTextRenderer(this.context, this.dimParentheticals, this.decorate);
  final BuildContext context;
  final bool dimParentheticals;
  final ChatTextDecoration? decorate;
  // 富文本解析：旁白括号灰化
  Widget _parseText(String text, bool isUser, {Widget? stamp}) {
    final codeBlockRegex = RegExp(r'```(\w*)\n([\s\S]*?)```', multiLine: true);

    final matches = codeBlockRegex.allMatches(text);
    if (matches.isEmpty) {
      return _renderPlainText(text, isUser, stamp: stamp);
    }

    final widgets = <Widget>[];
    int lastEnd = 0;

    for (final match in matches) {
      if (match.start > lastEnd) {
        final textPart = text.substring(lastEnd, match.start).trim();
        if (textPart.isNotEmpty) {
          widgets.add(_renderPlainText(textPart, isUser));
        }
      }

      final language = match.group(1)?.trim();
      final code = match.group(2)?.trim();

      if (code != null && code.isNotEmpty) {
        widgets.add(
          CodeCard(
            code: code,
            language: language?.isEmpty == true ? 'code' : language!,
            isUser: isUser,
          ),
        );
      }

      lastEnd = match.end;
    }

    if (lastEnd < text.length) {
      final textPart = text.substring(lastEnd).trim();
      if (textPart.isNotEmpty) {
        widgets.add(_renderPlainText(textPart, isUser));
      }
    }

    return Column(
      crossAxisAlignment: isUser
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      children: widgets,
    );
  }

  Widget _renderPlainText(String text, bool isUser, {Widget? stamp}) {
    final theme = TideTheme.of(context);
    final baseStyle = !theme.usesMessagingLayout
        ? chatLookMessageStyle(theme, isUser)
        : TextStyle(
            color: theme.isTelegram
                ? theme.textStrong
                : theme.isWechat
                ? (theme.isDark && !isUser
                      ? theme.textStrong
                      : const Color(0xFF111111))
                : (isUser ? Colors.white : theme.textStrong),
            fontSize: theme.isQq ? 14.5 : (theme.isWechat ? 15 : 14),
            fontFamily: 'TideFont',
            height: theme.usesMessagingLayout ? 1.4 : 1.5,
          );
    final span = decorate?.call(text, baseStyle);
    final spans = <TextSpan>[if (span != null) span];
    final reg = RegExp(r'\(.*?\)');
    final matches = span == null && dimParentheticals
        ? reg.allMatches(text)
        : const <RegExpMatch>[];
    int last = span == null ? 0 : text.length;
    for (final m in matches) {
      if (m.start > last) {
        spans.add(
          TextSpan(text: text.substring(last, m.start), style: baseStyle),
        );
      }
      spans.add(
        TextSpan(
          text: text.substring(m.start, m.end),
          style: baseStyle.copyWith(
            color:
                !theme.usesMessagingLayout &&
                    (theme.chatLook.affects(ChatLookPart.text) ||
                        theme.chatLook.color(
                              isUser
                                  ? ChatLookColor.outgoing
                                  : ChatLookColor.incoming,
                            ) !=
                            null)
                ? baseStyle.color?.withValues(alpha: .68)
                : theme.isWechat
                ? baseStyle.color?.withValues(alpha: .65)
                : (isUser
                      ? Colors.white.withValues(alpha: 0.6)
                      : theme.textWeak),
            fontSize: theme.chatLook.metric(ChatLookMetric.textSize) == null
                ? 12
                : baseStyle.fontSize! * 12 / 14,
            fontStyle: FontStyle.italic,
          ),
        ),
      );
      last = m.end;
    }
    if (last < text.length) {
      spans.add(TextSpan(text: text.substring(last), style: baseStyle));
    }
    Widget rich({TextHeightBehavior? height}) => span != null
        ? SelectableText.rich(
            span,
            style: baseStyle,
            textHeightBehavior: height,
          )
        : RichText(
            textScaler: MediaQuery.textScalerOf(context),
            textHeightBehavior: height,
            text: TextSpan(
              style: theme.usesMessagingLayout ? baseStyle : null,
              children: spans,
            ),
          );
    if (theme.isTelegram) {
      if (stamp != null) {
        return TelegramStampedText(
          text: TextSpan(style: baseStyle, children: spans),
          stamp: stamp,
          stampWidth: isUser ? 66 : 44,
        );
      }
      return rich();
    }
    const even = TextHeightBehavior(
      leadingDistribution: TextLeadingDistribution.even,
    );
    if (theme.isQq)
      return QqBubble(
        isUser: isUser,
        child: rich(height: even),
      );
    if (theme.isWechat)
      return WechatBubble(
        isUser: isUser,
        child: rich(height: even),
      );
    return SkyTideChatBubble(
      outgoing: isUser,
      child: rich(
        height: theme.chatLook.metric(ChatLookMetric.textHeight) == null
            ? chatLookLegacyTextHeight
            : const TextHeightBehavior(),
      ),
    );
  }
}

class ChatLinkPreviewCard extends StatefulWidget {
  const ChatLinkPreviewCard({
    super.key,
    required this.url,
    required this.isUser,
    this.isSearchSource = false,
  });
  final String url;
  final bool isUser;
  final bool isSearchSource;

  @override
  State<ChatLinkPreviewCard> createState() => _ChatLinkPreviewCardState();
}

class _ChatLinkPreviewCardState extends State<ChatLinkPreviewCard> {
  late Future<LinkPreviewData> _future;

  @override
  void initState() {
    super.initState();
    _future = LinkPreviewService.instance.fetchPreview(widget.url);
  }

  @override
  void didUpdateWidget(covariant ChatLinkPreviewCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _future = LinkPreviewService.instance.fetchPreview(widget.url);
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<LinkPreviewData>(
      future: _future,
      builder: (context, snapshot) {
        final theme = TideTheme.of(context);
        if (snapshot.connectionState == ConnectionState.waiting) {
          return _previewLoading(theme);
        }
        final data = snapshot.data;
        if (data == null || !data.isAvailable) return const SizedBox.shrink();
        return widget.isSearchSource || data.type == LinkType.web
            ? WebLinkCard(
                data: data,
                isUser: widget.isUser,
                originalUrl: widget.url,
              )
            : VideoShareCard(data: data, isUser: widget.isUser);
      },
    );
  }

  Widget _previewLoading(TideTheme theme) {
    return tideAppearanceSurface(
      context,
      'card.link',
      ChatLookCard(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * .75,
        ),
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: theme.buttonSecondary,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: theme.textWeak,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                '正在加载链接预览...',
                style: TextStyle(
                  fontSize: 12,
                  color: theme.textWeak,
                  fontFamily: 'TideFont',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class ChatPluginMessageCard extends StatelessWidget {
  const ChatPluginMessageCard({
    super.key,
    required this.encoded,
    required this.onFillPrompt,
  });
  final String encoded;
  final ValueChanged<String> onFillPrompt;

  @override
  Widget build(BuildContext context) {
    Map card;
    try {
      final decoded = jsonDecode(encoded);
      if (decoded is! Map || decoded['title'] is! String) {
        return const Text('卡片暂不可用');
      }
      card = decoded;
    } catch (_) {
      return const Text('卡片暂不可用');
    }
    final theme = TideTheme.of(context);
    final hex = card['color']?.toString() ?? '';
    final rgb = RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(hex)
        ? int.parse(hex.substring(1), radix: 16)
        : null;
    final accent = rgb == null ? theme.primary : Color(0xff000000 | rgb);
    final icon = switch (card['icon']) {
      'task' => Icons.task_alt_rounded,
      'calendar' => Icons.calendar_today_rounded,
      'star' => Icons.star_rounded,
      'info' => Icons.info_outline_rounded,
      _ => Icons.notes_rounded,
    };
    final width = switch (card['size']) {
      'compact' => 235.0,
      'wide' => 520.0,
      _ => 315.0,
    };
    final prompt = card['prompt']?.toString() ?? '';
    final body = card['body']?.toString() ?? '';
    final label = card['actionLabel']?.toString() ?? '';
    return Align(
      alignment: Alignment.centerLeft,
      child: SizedBox(
        width: width,
        child: FrostCard(
          liquid: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, color: accent),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      card['title'] as String,
                      style: TextStyle(
                        color: theme.textStrong,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
              if (body.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(body, style: TextStyle(color: theme.textStrong)),
              ],
              if (prompt.isNotEmpty)
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: theme.textStrong,
                  ),
                  onPressed: () => onFillPrompt(prompt),
                  child: Text(label.isEmpty ? '填入提示词' : label),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
