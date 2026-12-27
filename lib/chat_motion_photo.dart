import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

const chatLivePhotoType = 'live_photo';
const livePhotoReferencePrefix = 'VID-live_';
const groupLivePhotoReferencePrefix = 'VID-group_live_';
bool isChatStillImage(String path) => const {
  '.jpg',
  '.jpeg',
  '.png',
  '.webp',
  '.gif',
  '.bmp',
  '.heic',
  '.heif',
  '.avif',
}.contains(p.extension(path).toLowerCase());

String livePhotoReference(Object id, {bool group = false}) =>
    '${group ? groupLivePhotoReferencePrefix : livePhotoReferencePrefix}$id';

Future<T> withChatMotionVideo<T>(
  String path,
  Future<T> Function(String path) use,
) async {
  final photo = await ChatMotionPhoto.inspect(path);
  if (photo == null) throw const FormatException('实况照片的视频片段不可用');
  return photo.withVideo(use);
}

/// The original still and clip stay in one file so chat export, backup, and
/// media cleanup can use the same single path as an ordinary photograph.
class ChatMotionPhoto {
  const ChatMotionPhoto._(this.path, this._start, this._end, this._extension);

  final String path;
  final int _start, _end;
  final String _extension;

  static Future<ChatMotionPhoto?> inspect(String path) async {
    RandomAccessFile? file;
    try {
      file = await File(path).open();
      final size = await file.length();
      final header = await file.read(12);
      if (header.length != 12) return null;
      final range = header[0] == 0xff && header[1] == 0xd8
          ? await _jpegClip(file, size)
          : await _isoClip(file, size, header);
      if (range == null) return null;
      final extension = await _videoExtension(file, range.$1, range.$2);
      return extension == null
          ? null
          : ChatMotionPhoto._(path, range.$1, range.$2, extension);
    } on FileSystemException {
      return null;
    } finally {
      await file?.close();
    }
  }

  static Future<(int, int)?> _jpegClip(RandomAccessFile file, int size) async {
    var position = 2;
    // Read only JPEG headers, never scan compressed pixels for an MP4 signature.
    while (position + 4 <= size && position < 1024 * 1024) {
      await file.setPosition(position);
      final marker = await file.read(4);
      if (marker.length != 4 || marker[0] != 0xff) break;
      if (marker[1] == 0xff) {
        position++;
        continue;
      }
      if (marker[1] == 0xda || marker[1] == 0xd9) break;
      final length = marker[2] * 256 + marker[3];
      if (length < 2 || position + 2 + length > size) break;
      if (marker[1] == 0xe1) {
        final data = latin1.decode(await file.read(length - 2));
        const xmp = 'http://ns.adobe.com/xap/1.0/\x00';
        if (data.startsWith(xmp)) {
          final tags = data.substring(xmp.length);
          String? field(String input, String name) => RegExp(
            '\\b$name\\s*=\\s*["\']([^"\']*)["\']',
          ).firstMatch(input)?.group(1);
          final motion = field(tags, r'\w+:MotionPhoto');
          if (motion == '0') return null;
          if (motion == '1') {
            // Secondary items are laid out in directory order, counted from
            // EOF. Do not include a trailing depth/gain resource in the clip.
            var end = size;
            final items = RegExp(
              r'<[^<>]+\b\w+:Semantic\s*=[^<>]+>',
            ).allMatches(tags).toList();
            for (final item in items.reversed) {
              final tag = item.group(0)!;
              final semantic = field(tag, r'\w+:Semantic');
              if (semantic == 'Primary') break;
              final length = int.tryParse(field(tag, r'\w+:Length') ?? '');
              final padding = int.tryParse(field(tag, r'\w+:Padding') ?? '0');
              if (length == null ||
                  length < 0 ||
                  padding == null ||
                  padding < 0 ||
                  length + padding >= end) {
                break;
              }
              end -= padding;
              if (semantic == 'MotionPhoto' &&
                  field(tag, r'\w+:Mime') == 'video/mp4' &&
                  length > 0) {
                final start = end - length;
                if (start >= position + 2 + marker[2] * 256 + marker[3] &&
                    await _videoExtension(file, start, end) != null) {
                  return (start, end);
                }
                break;
              }
              end -= length;
            }
          }
          if (field(tags, r'\w+:MicroVideo') == '1') {
            final offset = int.tryParse(
              field(tags, r'\w+:MicroVideoOffset') ?? '',
            );
            if (offset != null &&
                offset > 0 &&
                size - offset >= position + 2 + length &&
                await _videoExtension(file, size - offset, size) != null) {
              return (size - offset, size);
            }
          }
        }
      }
      position += 2 + length;
    }
    return _samsungClip(file, size, position);
  }

  /// Older Samsung JPEGs put MotionPhoto_Data in the Samsung Extended Format
  /// trailer. Follow the directory instead of searching for arbitrary MP4 bytes.
  static Future<(int, int)?> _samsungClip(
    RandomAccessFile file,
    int size,
    int jpegHeaderEnd,
  ) async {
    if (size < 32) return null;
    await file.setPosition(size - 8);
    final footer = await file.read(8);
    if (footer.length != 8 || _type(footer, 4) != 'SEFT') return null;
    final length = ByteData.sublistView(footer).getUint32(0, Endian.little);
    final start = size - 8 - length;
    if (length < 12 || length > 65535 || start < jpegHeaderEnd) return null;
    await file.setPosition(start);
    final table = await file.read(length);
    if (table.length != length || _type(table, 0) != 'SEFH') return null;
    final entries = ByteData.sublistView(table);
    final count = entries.getUint32(8, Endian.little);
    if (12 + count * 12 > length) return null;
    const name = 'MotionPhoto_Data';
    for (var i = 0; i < count; i++) {
      final entry = 12 + 12 * i;
      if (entries.getUint16(entry + 2, Endian.little) != 0x0a30) continue;
      final offset = entries.getUint32(entry + 4, Endian.little);
      final size = entries.getUint32(entry + 8, Endian.little);
      final block = start - offset;
      final payload = block + 8 + name.length;
      final end = block + size;
      if (block < jpegHeaderEnd || end > start || payload >= end) continue;
      await file.setPosition(block);
      final header = await file.read(8 + name.length);
      if (header.length != 8 + name.length ||
          ByteData.sublistView(header).getUint32(4, Endian.little) !=
              name.length ||
          latin1.decode(header.sublist(8)) != name) {
        continue;
      }
      if (end - payload == 12) {
        final pointer = await file.read(12);
        if (pointer.length != 12 || _type(pointer, 0) != 'mpv2') continue;
        final data = ByteData.sublistView(pointer);
        final videoStart = data.getUint32(4);
        final videoEnd = videoStart + data.getUint32(8);
        if (videoStart >= jpegHeaderEnd && videoEnd <= block) {
          return (videoStart, videoEnd);
        }
      } else {
        return (payload, end);
      }
    }
    return null;
  }

  static Future<(int, int)?> _isoClip(
    RandomAccessFile file,
    int size,
    Uint8List header,
  ) async {
    // HEIC/AVIF Motion Photo: the clip is in a top-level mpvd box.
    if (_type(header, 4) != 'ftyp') return null;
    final brandsSize = _uint32(header);
    if (brandsSize < 16 || brandsSize > 4096 || brandsSize > size) return null;
    await file.setPosition(8);
    final brands = await file.read(brandsSize - 8);
    const imageBrands = {'heic', 'heix', 'mif1', 'avif', 'msf1', 'avis'};
    if (![
      for (var i = 0; i + 4 <= brands.length; i += 4)
        if (i != 4) _type(brands, i),
    ].any(imageBrands.contains)) {
      return null;
    }
    var pos = brandsSize;
    for (var count = 0; count < 512 && pos + 8 <= size; count++) {
      final box = await _box(file, pos, size);
      if (box == null) return null;
      if (box.type == 'mpvd' && box.end == size) {
        return (pos + box.headerSize, box.end);
      }
      pos = box.end;
    }
    return null;
  }

  static Future<String?> _videoExtension(
    RandomAccessFile file,
    int start,
    int end,
  ) async {
    var pos = start;
    var videoTrack = false, samples = false;
    var extension = 'mp4';
    for (var count = 0; count < 512 && pos < end; count++) {
      final box = await _box(file, pos, end);
      if (box == null) return null;
      if (pos == start) {
        if (box.type != 'ftyp' || box.end - pos < box.headerSize + 8)
          return null;
        final brand = await file.read(4);
        if (brand.length != 4) return null;
        if (_type(brand, 0) == 'qt  ') extension = 'mov';
      }
      if (box.type == 'moov') {
        videoTrack =
            videoTrack ||
            await _hasVideoTrack(file, pos + box.headerSize, box.end);
      }
      if (box.type == 'mdat' && box.end - pos > box.headerSize) samples = true;
      pos = box.end;
    }
    return pos == end && videoTrack && samples ? extension : null;
  }

  static Future<bool> _hasVideoTrack(
    RandomAccessFile file,
    int start,
    int end, [
    int depth = 0,
  ]) async {
    var pos = start;
    const container = ['trak', 'mdia'];
    for (var count = 0; count < 256 && pos < end; count++) {
      final box = await _box(file, pos, end);
      if (box == null) return false;
      final data = pos + box.headerSize;
      if (depth < container.length &&
          box.type == container[depth] &&
          await _hasVideoTrack(file, data, box.end, depth + 1)) {
        return true;
      }
      if (depth == container.length &&
          box.type == 'hdlr' &&
          box.end - data >= 12) {
        await file.setPosition(data + 8);
        final handler = await file.read(4);
        if (handler.length == 4 && _type(handler, 0) == 'vide') return true;
      }
      pos = box.end;
    }
    return false;
  }

  static int _uint32(Uint8List data) => ByteData.sublistView(data).getUint32(0);
  static String _type(Uint8List data, int offset) =>
      String.fromCharCodes(data.getRange(offset, offset + 4));

  static Future<({String type, int end, int headerSize})?> _box(
    RandomAccessFile file,
    int start,
    int limit,
  ) async {
    if (limit - start < 8) return null;
    await file.setPosition(start);
    final header = await file.read(8);
    if (header.length != 8) return null;
    var length = _uint32(header);
    var headerSize = 8;
    if (length == 1) {
      if (limit - start < 16) return null;
      final extra = await file.read(8);
      if (extra.length != 8) return null;
      length = ByteData.sublistView(extra).getUint64(0);
      headerSize = 16;
    } else if (length == 0) {
      length = limit - start;
    }
    if (length < headerSize || length > limit - start) return null;
    return (
      type: _type(header, 4),
      end: start + length,
      headerSize: headerSize,
    );
  }

  /// Scope extracted clips to a player route or a video request; never store
  /// the temporary MP4 as a message or as the source of a history reference.
  Future<T> withVideo<T>(Future<T> Function(String path) use) async {
    final temp = await Directory.systemTemp.createTemp('skytide_live_');
    try {
      final clip = File(p.join(temp.path, 'motion.$_extension'));
      await File(path).openRead(_start, _end).pipe(clip.openWrite());
      if (await clip.length() != _end - _start) {
        throw const FormatException('实况视频片段不完整');
      }
      return await use(clip.path);
    } finally {
      try {
        await temp.delete(recursive: true);
      } on FileSystemException {
        // The OS may still be releasing a player file handle.
      }
    }
  }
}
