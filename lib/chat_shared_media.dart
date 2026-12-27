import 'photo_image_provider.dart';
import 'tide_popover.dart';
import 'tide_button_feedback.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'chat_image.dart';
import 'chat_look.dart';
import 'chat_media_gallery.dart';
import 'chat_motion_photo_view.dart';
import 'global_notice.dart';
import 'image_detail_page.dart';
import 'theme.dart';

Widget chatStickerPreview(String path, {required BoxFit fit, int? cacheWidth}) {
  if (path.isEmpty || !File(path).existsSync()) {
    return const ColoredBox(
      color: Colors.transparent,
      child: Center(child: Icon(Icons.broken_image_outlined)),
    );
  }
  if (path.toLowerCase().endsWith('.svg')) {
    return SvgPicture.file(File(path), fit: fit);
  }
  return Image.file(File(path), fit: fit, cacheWidth: cacheWidth);
}

void previewChatImage(BuildContext context, String path) {
  Navigator.push(
    context,
    PageRouteBuilder(
      pageBuilder: (c, a, s) => ImageDetailPage(
        path: path,
        onSave: () =>
            ChatMediaGallery.saveWithNotice(path, ChatGalleryMedia.image),
      ),
      transitionsBuilder: (c, a, s, child) =>
          FadeTransition(opacity: a, child: child),
    ),
  );
}

Future<void> openChatAttachment(String? documentPath) async {
  try {
    if (documentPath == null || !await File(documentPath).exists()) {
      GlobalNotice.show('文件不存在或已被清理');
      return;
    }
    await const MethodChannel(
      'skytide.native.channel',
    ).invokeMethod<void>('openChatFile', {'path': documentPath});
  } on PlatformException catch (error) {
    GlobalNotice.show('打开文件失败：${error.message ?? '无法启动应用选择器'}');
  } catch (_) {
    GlobalNotice.show('打开文件失败，请稍后重试');
  }
}

class ChatPhotoMessage extends StatelessWidget {
  const ChatPhotoMessage({
    super.key,
    required this.path,
    this.sticker = false,
    this.hasText = false,
    this.livePhoto = false,
  });
  final String path;
  final bool sticker, hasText, livePhoto;

  @override
  Widget build(BuildContext context) {
    final theme = TideTheme.of(context);
    if (!File(path).existsSync()) {
      if (sticker) return const SizedBox.shrink();
      return Container(
        width: 144,
        height: 72,
        alignment: Alignment.center,
        margin: const EdgeInsets.only(bottom: 4),
        decoration: BoxDecoration(
          color: theme.buttonSecondary,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          '图片不可用',
          style: TextStyle(
            fontSize: 12,
            color: theme.textWeak,
            fontFamily: 'TideFont',
          ),
        ),
      );
    }
    final gap = sticker
        ? (hasText ? 8.0 : 0.0)
        : (hasText
              ? theme.chatLook.size(ChatLookMetric.imageGap, 8)
              : theme.chatLook.size(ChatLookMetric.imageGap));
    return Padding(
      padding: EdgeInsets.only(bottom: gap),
      child: GestureDetector(
        onTap: () => livePhoto
            ? playChatMotionPhoto(context, path)
            : previewChatImage(context, path),
        child: sticker
            ? ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  width: 112,
                  height: 112,
                  child: chatStickerPreview(
                    path,
                    fit: BoxFit.cover,
                    cacheWidth: 224,
                  ),
                ),
              )
            : livePhoto
            ? Stack(
                children: [
                  ChatImage(path: path),
                  const Positioned(
                    top: 7,
                    right: 7,
                    child: ChatMotionPhotoBadge(),
                  ),
                ],
              )
            : ChatImage(path: path),
      ),
    );
  }
}

Future<String?> showChatAttachmentMenu(BuildContext triggerContext) =>
    showTidePopover<String>(
      context: triggerContext,
      preferAbove: true,
      builder: (_) => const Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TidePopoverItem(
            icon: Icons.camera_alt_outlined,
            label: '相机',
            value: 'camera',
          ),
          TidePopoverItem(
            icon: Icons.image_outlined,
            label: '照片',
            value: 'img',
          ),
          TidePopoverItem(
            icon: Icons.play_circle_outline_rounded,
            label: '视频',
            value: 'video',
          ),
          TidePopoverItem(
            icon: Icons.attach_file_rounded,
            label: '文件',
            value: 'file',
          ),
        ],
      ),
    );

class ChatAttachmentPreview extends StatelessWidget {
  const ChatAttachmentPreview({
    super.key,
    required this.images,
    required this.files,
    required this.onRemove,
  });
  final List<String> images, files;
  final ValueChanged<String> onRemove;

  IconData _attachmentIcon(String path) {
    final extension = path.split('.').last.toLowerCase();
    if (const {'zip', 'rar', '7z', 'tar', 'gz'}.contains(extension)) {
      return Icons.folder_zip_rounded;
    }
    if (const {
      'dart',
      'js',
      'ts',
      'py',
      'java',
      'kt',
      'cpp',
      'c',
      'html',
      'css',
      'json',
      'yaml',
      'yml',
      'xml',
      'md',
    }.contains(extension)) {
      return Icons.code_rounded;
    }
    if (const {'pdf', 'doc', 'docx', 'txt', 'rtf'}.contains(extension)) {
      return Icons.description_rounded;
    }
    if (const {'xls', 'xlsx', 'csv'}.contains(extension)) {
      return Icons.table_chart_rounded;
    }
    if (const {'mp3', 'wav', 'm4a', 'aac', 'ogg', 'flac'}.contains(extension)) {
      return Icons.audio_file_rounded;
    }
    if (const {'mp4', 'mov', 'mkv', 'avi', 'webm'}.contains(extension)) {
      return Icons.video_file_rounded;
    }
    return Icons.insert_drive_file_rounded;
  }

  @override
  Widget build(BuildContext context) {
    final theme = TideTheme.of(context);
    final paths = [...images, ...files];
    if (paths.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 62,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: paths.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (_, index) {
          final path = paths[index];
          final isImage = images.contains(path);
          return SizedBox(
            width: isImage ? 62 : 140,
            child: Stack(
              children: [
                Positioned.fill(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: isImage
                        ? Image(
                            image: photoImageProvider(path),
                            fit: BoxFit.cover,
                          )
                        : Tooltip(
                            message: path.split(Platform.pathSeparator).last,
                            child: Container(
                              color: theme.surfaceVariant,
                              alignment: Alignment.center,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    _attachmentIcon(path),
                                    size: 22,
                                    color: theme.primary,
                                  ),
                                  const SizedBox(width: 5),
                                  Expanded(
                                    child: Text(
                                      path.split(Platform.pathSeparator).last,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 10,
                                        color: theme.textWeak,
                                        fontFamily: 'TideFont',
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                  ),
                ),
                Positioned(
                  top: 0,
                  right: 0,
                  child: Material(
                    color: Colors.black54,
                    shape: const CircleBorder(),
                    child: TideInkButton(
                      customBorder: const CircleBorder(),
                      onTap: () => onRemove(path),
                      child: const Padding(
                        padding: EdgeInsets.all(3),
                        child: Icon(
                          Icons.close_rounded,
                          size: 14,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class ChatExpressionPreview extends StatelessWidget {
  const ChatExpressionPreview({
    super.key,
    required this.path,
    this.emoji = false,
    required this.onRemove,
  });
  final String path;
  final bool emoji;
  final VoidCallback onRemove;
  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 62,
      width: 62,
      child: Stack(
        children: [
          Positioned.fill(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: emoji
                  ? Image.asset(path, fit: BoxFit.cover)
                  : chatStickerPreview(path, fit: BoxFit.cover),
            ),
          ),
          Positioned(
            top: 0,
            right: 0,
            child: Material(
              color: Colors.black54,
              shape: const CircleBorder(),
              child: TideInkButton(
                customBorder: const CircleBorder(),
                onTap: onRemove,
                child: const Padding(
                  padding: EdgeInsets.all(3),
                  child: Icon(
                    Icons.close_rounded,
                    size: 14,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
