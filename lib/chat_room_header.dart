import 'ui_components.dart';
import 'telegram_theme_widgets.dart';
import 'qq_theme_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'chat_look.dart';
import 'chat_look_widgets.dart';
import 'theme.dart';
import 'tide_appearance_surface.dart';
import 'tide_button_feedback.dart';

typedef ChatHeaderAction = ({
  IconData icon,
  String? label,
  VoidCallback? onPressed,
  bool accent,
});

bool usesFloatingSkyTideChatHeader(TideTheme theme) =>
    !theme.usesMessagingLayout &&
    effectiveChatMaterial(theme, ChatLookPart.header).isFloatingHeader;

class SkyTideRoomHeader extends StatelessWidget {
  const SkyTideRoomHeader({
    super.key,
    required this.title,
    required this.background,
    required this.actions,
    this.subtitle,
    this.floating = false,
  });
  final String title;
  final Color background;
  final List<ChatHeaderAction> actions;
  final String? subtitle;
  final bool floating;

  @override
  Widget build(BuildContext context) {
    final theme = TideTheme.of(context);
    final lightSurface = chatLookLightHeader(theme, background);
    final foreground = chatLookHeaderForeground(theme, background);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: floating ? Colors.transparent : background,
        statusBarIconBrightness: lightSurface
            ? Brightness.dark
            : Brightness.light,
        statusBarBrightness: lightSurface ? Brightness.light : Brightness.dark,
      ),
      child: tideAppearanceSurface(
        context,
        'chat.header',
        SkyTideChatHeaderSurface(
          background: background,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compact =
                  theme.chatLook.affects(ChatLookPart.header) &&
                  constraints.maxWidth < 290;
              Widget action(
                IconData icon,
                VoidCallback? onPressed,
                Color color, {
                String? tooltip,
              }) => IconButton(
                constraints: compact
                    ? const BoxConstraints.tightFor(width: 40, height: 48)
                    : null,
                padding: compact ? EdgeInsets.zero : null,
                tooltip: tooltip,
                icon: Icon(icon, size: 20, color: color),
                onPressed: onPressed,
              );
              return Row(
                children: [
                  TideTapGesture(
                    onTap: () {
                      TideHaptics.tap();
                      Navigator.pop(context);
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Icon(
                        Icons.arrow_back_ios_rounded,
                        size: 20,
                        color: foreground,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: theme.chatLook.size(
                              ChatLookMetric.headerTextSize,
                            ),
                            fontWeight: FontWeight.w700,
                            fontFamily: 'TideFont',
                            color: foreground,
                          ),
                        ),
                        if (subtitle != null)
                          Text(
                            subtitle!,
                            style: TextStyle(
                              fontSize: 11,
                              color: theme.primary,
                              fontFamily: 'TideFont',
                            ),
                          ),
                      ],
                    ),
                  ),
                  for (final item in actions)
                    action(
                      item.icon,
                      item.onPressed,
                      item.accent
                          ? theme.primary
                          : foreground.withValues(alpha: .72),
                      tooltip: item.label,
                    ),
                ],
              );
            },
          ),
        ),
        paintFill: false,
      ),
    );
  }
}

class MessagingRoomHeader extends StatelessWidget {
  const MessagingRoomHeader({
    super.key,
    required this.title,
    this.avatar,
    this.subtitle,
    this.onMenu,
    this.onTelegramMenu,
  });
  final String title;
  final String? avatar, subtitle;
  final VoidCallback? onMenu;
  final Future<void> Function(BuildContext, VoidCallback)? onTelegramMenu;
  @override
  Widget build(BuildContext context) {
    final theme = TideTheme.of(context);
    if (theme.isTelegram) return _telegramHeader(context);
    if (theme.isQq) return _qqHeader(context);
    return _wechatHeader(context);
  }

  Widget _qqHeader(BuildContext context) {
    final theme = TideTheme.of(context);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: theme.isDark
            ? Brightness.light
            : Brightness.dark,
        statusBarBrightness: theme.isDark ? Brightness.dark : Brightness.light,
      ),
      child: QqFrostedBar(
        child: tideAppearanceSurface(
          context,
          'chat.header',
          SafeArea(
            bottom: false,
            child: SizedBox(
              height: 48,
              child: Row(
                children: [
                  IconButton(
                    tooltip: '返回',
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(
                      Icons.arrow_back_ios_new,
                      color: theme.textStrong,
                      size: 20,
                    ),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          title,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: theme.textStrong,
                            fontSize: 17,
                          ),
                        ),
                        if (subtitle != null)
                          Text(
                            subtitle!,
                            style: TextStyle(
                              color: theme.textWeak,
                              fontSize: 11,
                            ),
                          ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '聊天设置',
                    icon: Icon(Icons.more_horiz, color: theme.textStrong),
                    onPressed: onMenu,
                  ),
                  const SizedBox(width: 6),
                ],
              ),
            ),
          ),
          material: 'frosted',
        ),
      ),
    );
  }

  Widget _wechatHeader(BuildContext context) {
    final theme = TideTheme.of(context);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor:
            (tideAppearanceFill(context, 'chat.header') ?? theme.wechatBar),
        statusBarIconBrightness: theme.isDark
            ? Brightness.light
            : Brightness.dark,
        statusBarBrightness: theme.isDark ? Brightness.dark : Brightness.light,
      ),
      child: tideAppearanceSurface(
        context,
        'chat.header',
        ColoredBox(
          color:
              (tideAppearanceFill(context, 'chat.header') ?? theme.wechatBar),
          child: SafeArea(
            bottom: false,
            child: Container(
              height: 56,
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: theme.divider, width: .5),
                ),
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 48,
                    child: IconButton(
                      tooltip: '返回',
                      icon: Icon(
                        Icons.arrow_back_ios_new,
                        size: 22,
                        color: theme.textStrong,
                      ),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          title,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: theme.textStrong,
                          ),
                        ),
                        if (subtitle != null)
                          Text(
                            subtitle!,
                            style: TextStyle(
                              fontSize: 11,
                              color: theme.textWeak,
                            ),
                          ),
                      ],
                    ),
                  ),
                  SizedBox(
                    width: 48,
                    child: IconButton(
                      tooltip: '聊天信息',
                      icon: Icon(
                        Icons.more_horiz,
                        color: theme.textStrong,
                        size: 24,
                      ),
                      onPressed: onMenu,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        paintFill: false,
      ),
    );
  }

  Widget _telegramHeader(BuildContext context) {
    final theme = TideTheme.of(context);
    Widget button(IconData icon, String label, VoidCallback action) =>
        TelegramGlass(
          fillOpacity: theme.isDark ? .48 : .52,
          child: SizedBox(
            width: 48,
            height: 48,
            child: IconButton(
              tooltip: label,
              onPressed: action,
              icon: Icon(icon, color: theme.textStrong),
            ),
          ),
        );
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(7, 5, 7, 12),
        child: Row(
          children: [
            button(
              Icons.arrow_back_rounded,
              '返回',
              () => Navigator.pop(context),
            ),
            const SizedBox(width: 7),
            Expanded(
              child: TelegramGlass(
                fillOpacity: theme.isDark ? .48 : .52,
                child: tideAppearanceSurface(
                  context,
                  'chat.header',
                  SizedBox(
                    height: 48,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        Positioned(
                          left: 3,
                          child: SkyTideAvatar(
                            name: title,
                            path: avatar,
                            size: 42,
                            radius: 21,
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 48),
                          child: Stack(
                            alignment: Alignment.center,
                            children: [
                              AnimatedAlign(
                                duration: const Duration(milliseconds: 260),
                                curve: Curves.easeOutCubic,
                                alignment: subtitle != null
                                    ? const Alignment(0, -.55)
                                    : Alignment.center,
                                child: Text(
                                  title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 17,
                                    fontWeight: FontWeight.w600,
                                    color: theme.textStrong,
                                  ),
                                ),
                              ),
                              Align(
                                alignment: const Alignment(0, .72),
                                child: AnimatedOpacity(
                                  duration: const Duration(milliseconds: 180),
                                  opacity: subtitle != null ? 1 : 0,
                                  child: Text(
                                    subtitle ?? '',
                                    style: TextStyle(
                                      fontSize: 10,
                                      color: theme.primary,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  material: 'frosted',
                  radius: BorderRadius.circular(24),
                ),
              ),
            ),
            const SizedBox(width: 7),
            TelegramChatMenuIsland(
              onPressed:
                  onTelegramMenu ??
                  (_, close) async {
                    close();
                    onMenu?.call();
                  },
            ),
          ],
        ),
      ),
    );
  }
}

class GroupRoomHeader extends StatelessWidget {
  const GroupRoomHeader({
    super.key,
    required this.title,
    required this.avatar,
    required this.background,
    this.subtitle,
    this.onCall,
    this.onSettings,
  });
  final String title, avatar;
  final Color background;
  final String? subtitle;
  final VoidCallback? onCall, onSettings;

  @override
  Widget build(BuildContext context) {
    final theme = TideTheme.of(context);
    if (theme.usesMessagingLayout) {
      return MessagingRoomHeader(
        title: title,
        avatar: avatar,
        subtitle: subtitle,
        onMenu: () => showTideSheet(
          context: context,
          height: 152,
          child: Column(
            children: [
              ListTile(
                title: const Text('群语音'),
                onTap: onCall == null
                    ? null
                    : () {
                        Navigator.pop(context);
                        onCall!();
                      },
              ),
              ListTile(
                title: const Text('群聊设置'),
                onTap: onSettings == null
                    ? null
                    : () {
                        Navigator.pop(context);
                        onSettings!();
                      },
              ),
            ],
          ),
        ),
      );
    }
    return SkyTideRoomHeader(
      title: title,
      background: background,
      subtitle: subtitle,
      floating: usesFloatingSkyTideChatHeader(theme),
      actions: [
        (
          icon: Icons.call_rounded,
          label: '群语音',
          onPressed: onCall,
          accent: true,
        ),
        (
          icon: Icons.menu_rounded,
          label: '群聊设置',
          onPressed: onSettings,
          accent: false,
        ),
      ],
    );
  }
}
