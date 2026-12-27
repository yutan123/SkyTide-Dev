import 'dart:io';

import 'package:flutter/material.dart';

import 'default_chat_background.dart';
import 'telegram_theme_widgets.dart';
import 'theme.dart';
import 'wallpaper_readability.dart';

/// Shared foreground palette for both kinds of conversation.
class ChatRoomWallpaperScope extends StatelessWidget {
  const ChatRoomWallpaperScope({
    super.key,
    required this.path,
    required this.inheritGlobal,
    required this.child,
  });

  final String? path;
  final bool inheritGlobal;
  final Widget child;

  @override
  Widget build(BuildContext context) => LocalWallpaperReadability(
    active: path != null,
    child: WallpaperSampleSurface(
      image: path == null ? null : FileImage(File(path!)),
      inheritWhenEmpty: inheritGlobal,
      background: TideTheme.of(context).pageBackground,
      child: child,
    ),
  );
}

class ChatRoomWallpaper extends StatelessWidget {
  const ChatRoomWallpaper({
    super.key,
    required this.path,
    required this.inheritGlobal,
  });

  final String? path;
  final bool inheritGlobal;

  @override
  Widget build(BuildContext context) {
    final theme = TideTheme.of(context);
    final fallback = inheritGlobal && theme.hasGlobalBackground
        ? const TideBackground(child: SizedBox.expand())
        : theme.isTelegram
        ? const TelegramWallpaper()
        : const DefaultChatBackground();
    final local = path;
    return local == null
        ? fallback
        : Image.file(
            File(local),
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => fallback,
          );
  }
}
