import 'package:flutter/material.dart';

import 'theme.dart';
import 'bot_state.dart';
import 'tide_appearance_surface.dart';
import 'ui_components.dart';
import 'wallpaper_readability.dart';

/// Shared robot/group list surface; secondary lists can supply their own action.
class ConversationListCard extends StatelessWidget {
  const ConversationListCard({
    super.key,
    required this.bot,
    this.onTap,
    this.trailing,
    this.showPreview = true,
  });

  final Map<String, dynamic> bot;
  final VoidCallback? onTap;
  final Widget? trailing;
  final bool showPreview;

  Widget _messagingRow(BuildContext context) {
    final theme = TideTheme.of(context);
    final pinned = bot['is_pinned'] == 1;
    final disabled = isBotDisabled(bot['is_disabled']);
    final color = (theme.isQq || theme.isTelegram)
        ? (pinned
              ? (theme.isDark
                    ? const Color(0xFF272930)
                    : const Color(0xFFECEEF5))
              : theme.surface)
        : (pinned ? theme.wechatBar : theme.surface);
    return TideDecoratedCard(
      target: 'card.bot',
      decoration: BoxDecoration(
        color: color,
        border: pinned && theme.useLiquidGlass
            ? Border(left: BorderSide(color: theme.primary, width: 2))
            : null,
      ),
      padding: const EdgeInsets.only(left: 16),
      child: Row(
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(
                  (theme.isQq || theme.isTelegram)
                      ? (theme.isTelegram ? 28 : 26)
                      : 5,
                ),
                child: SkyTideAvatar(
                  name: bot['name']?.toString() ?? '',
                  path: bot['avatar']?.toString(),
                  size: (theme.isQq || theme.isTelegram)
                      ? (theme.isTelegram ? 56 : 52)
                      : 42,
                  radius: (theme.isQq || theme.isTelegram)
                      ? (theme.isTelegram ? 28 : 26)
                      : 5,
                ),
              ),
              if (bot['unread'] == true)
                Positioned(
                  right: -4,
                  top: -4,
                  child: Container(
                    width: 10,
                    height: 10,
                    decoration: const BoxDecoration(
                      color: Color(0xFFFA5151),
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Container(
              constraints: BoxConstraints(
                minHeight: (theme.isQq || theme.isTelegram) ? 78 : 76,
              ),
              padding: const EdgeInsets.only(top: 13, bottom: 13, right: 16),
              decoration: BoxDecoration(
                border: (theme.isQq || theme.isTelegram)
                    ? null
                    : Border(
                        bottom: BorderSide(color: theme.divider, width: .5),
                      ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        WallpaperText(
                          bot['name']?.toString() ?? '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            color: theme.textStrong,
                          ),
                        ),
                        if (showPreview) const SizedBox(height: 5),
                        if (showPreview)
                          WallpaperText(
                            bot['preview']?.toString().isNotEmpty == true
                                ? bot['preview'].toString()
                                : '点击开始对话',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              color: theme.textWeak,
                            ),
                            secondary: true,
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (trailing case final action?)
                    action
                  else
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        WallpaperText(
                          fmtTime(bot['lastTime'] as int? ?? 0),
                          style: TextStyle(fontSize: 11, color: theme.textWeak),
                          secondary: true,
                        ),
                        if (disabled)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Icon(
                              Icons.notifications_off_outlined,
                              size: 16,
                              color: theme.textWeak,
                            ),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final av = (bot['avatar'] as String?) ?? '';
    if (TideTheme.of(context).usesMessagingLayout)
      return _messagingRow(context);
    return GlassCard(
      appearanceTarget: 'card.bot',
      liquid: true,
      padding: const EdgeInsets.all(14),
      onTap: onTap,
      child: Row(
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              SkyTideAvatar(
                name: bot['name'] as String? ?? '',
                path: av,
                size: 56,
              ),
              if (bot['unread'] == true)
                Positioned(
                  right: -1,
                  top: -1,
                  child: Container(
                    width: 12,
                    height: 12,
                    decoration: BoxDecoration(
                      color: const Color(0xFFE74C3C),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: TideTheme.of(context).bgColor,
                        width: 2,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (((bot['is_pinned'] as int?) ?? 0) == 1) ...[
                      Icon(
                        Icons.push_pin_rounded,
                        size: 14,
                        color: TideTheme.of(context).primary,
                      ),
                      const SizedBox(width: 2),
                    ],
                    if (bot['is_disabled'] == 1 ||
                        bot['is_disabled'] == true) ...[
                      const Icon(
                        Icons.pause_circle_filled_rounded,
                        size: 17,
                        color: Color(0xFFE67E22),
                      ),
                      const SizedBox(width: 4),
                    ],
                    Flexible(
                      child: WallpaperText(
                        bot['name'] as String? ?? '',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          fontFamily: 'TideFont',
                          color: TideTheme.of(context).textStrong,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                if (showPreview) const SizedBox(height: 3),
                if (showPreview)
                  WallpaperText(
                    bot['preview'] as String? ?? '点击开始对话',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      color: TideTheme.of(context).textWeak,
                      fontFamily: 'TideFont',
                    ),
                    secondary: true,
                  ),
              ],
            ),
          ),
          if (trailing case final action?)
            action
          else
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                WallpaperText(
                  fmtTime(bot['lastTime'] as int? ?? 0),
                  style: TextStyle(
                    fontSize: 11,
                    color: TideTheme.of(context).textWeak,
                    fontFamily: 'TideFont',
                  ),
                  secondary: true,
                ),
                const SizedBox(height: 4),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 16,
                  color: TideTheme.of(context).textFaint,
                ),
              ],
            ),
        ],
      ),
    );
  }
}
