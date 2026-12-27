import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'chat_motion_photo.dart';
import 'chat_video.dart';
import 'global_notice.dart';
import 'media_storage_service.dart';

Future<void> playChatMotionPhoto(BuildContext context, String path) async {
  try {
    final photo = await ChatMotionPhoto.inspect(
      await MediaStorageService.instance.resolve(path),
    );
    if (photo == null) throw const FormatException('实况文件没有可用的视频片段');
    await photo.withVideo((clip) async {
      if (!context.mounted) return;
      final route = MaterialPageRoute<void>(
        builder: (_) => ChatVideoPlayerPage(path: clip),
      );
      await Navigator.of(context).push<void>(route);
      await route.completed;
    });
  } catch (_) {
    if (context.mounted) GlobalNotice.show('实况片段无法播放或已被清理');
  }
}

class ChatMotionPhotoBadge extends StatelessWidget {
  const ChatMotionPhotoBadge({super.key});

  @override
  Widget build(BuildContext context) => Semantics(
    label: '实况照片',
    child: Container(
      width: 28,
      height: 28,
      padding: const EdgeInsets.all(5),
      decoration: const BoxDecoration(
        shape: BoxShape.circle,
        color: Colors.black54,
      ),
      child: const CustomPaint(painter: _MotionIcon()),
    ),
  );
}

class _MotionIcon extends CustomPainter {
  const _MotionIcon();

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final scale = size.shortestSide / 18;
    final white = Paint()..color = Colors.white;
    for (var i = 0; i < 12; i++) {
      final angle = i * math.pi / 6;
      canvas.drawCircle(
        center + Offset(math.cos(angle), math.sin(angle)) * (8 * scale),
        .72 * scale,
        white,
      );
    }
    canvas.drawCircle(
      center,
      5.2 * scale,
      white
        ..strokeWidth = 1.3 * scale
        ..style = PaintingStyle.stroke,
    );
    canvas.drawCircle(center, 1.6 * scale, white..style = PaintingStyle.fill);
  }

  @override
  bool shouldRepaint(covariant _MotionIcon oldDelegate) => false;
}
