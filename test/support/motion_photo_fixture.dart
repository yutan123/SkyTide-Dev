import 'dart:convert';
import 'dart:typed_data';

List<int> uint32(int value, [Endian endian = Endian.big]) =>
    (ByteData(4)..setUint32(0, value, endian)).buffer.asUint8List();

List<int> box(String type, List<int> data) => [
  ...uint32(data.length + 8),
  ...ascii.encode(type),
  ...data,
];

// Structural test data only. No real media decoder is needed for these tests.
List<int> motionClip({String handler = 'vide'}) => [
  ...box('ftyp', [...ascii.encode('isom'), ...uint32(0)]),
  ...box('mdat', [1, 2, 3, 4]),
  ...box(
    'moov',
    box(
      'trak',
      box(
        'mdia',
        box('hdlr', [...List.filled(8, 0), ...ascii.encode(handler)]),
      ),
    ),
  ),
];

List<int> motionJpeg(String xmp, List<int> tail) {
  final packet = ascii.encode('http://ns.adobe.com/xap/1.0/\x00$xmp');
  final length = packet.length + 2;
  return [
    255,
    216,
    255,
    225,
    length >> 8,
    length & 255,
    ...packet,
    255,
    217,
    ...tail,
  ];
}

List<int> legacyMotionJpeg(List<int> clip) => motionJpeg(
  '<rdf:Description GCamera:MicroVideo="1" GCamera:MicroVideoOffset="${clip.length}"/>',
  clip,
);

List<int> samsungMotionJpeg(List<int> clip, {bool pointer = false}) {
  final jpeg = motionJpeg('<rdf:Description/>', const []);
  const name = 'MotionPhoto_Data';
  final body = [
    ...uint32(0x0a300000, Endian.little),
    ...uint32(name.length, Endian.little),
    ...ascii.encode(name),
    if (pointer) ...[
      ...ascii.encode('mpv2'),
      ...uint32(jpeg.length),
      ...uint32(clip.length),
    ] else
      ...clip,
  ];
  const tableSize = 24;
  return [
    ...jpeg,
    if (pointer) ...clip,
    ...body,
    ...ascii.encode('SEFH'),
    ...uint32(101, Endian.little),
    ...uint32(1, Endian.little),
    ...uint32(0x0a300000, Endian.little),
    ...uint32(body.length, Endian.little),
    ...uint32(body.length, Endian.little),
    ...uint32(tableSize, Endian.little),
    ...ascii.encode('SEFT'),
  ];
}
