import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skytide/plugin_archive.dart';

import 'plugin_archive_check.dart' show Entry, zip;

void main() {
  const chat = [
    {'id': 'details', 'label': '私聊信息'},
  ];
  const group = [
    {'id': 'details', 'label': '群聊信息', 'icon': 'assets/details.png'},
  ];
  final manifest = {
    'id': 'skytide.test.composer',
    'name': 'Composer toolbar',
    'version': '1.0.0',
    'entry': 'main.js',
    'requiredCapabilities': ['chat.composerActions', 'group.composerActions'],
    'chatComposerActions': chat,
    'groupComposerActions': group,
  };

  Object decode([Map<String, Object?> changes = const {}]) =>
      PluginArchive.decode(
        zip([
          Entry(
            'manifest.json',
            utf8.encode(jsonEncode({...manifest, ...changes})),
          ),
          Entry('main.js', utf8.encode('// test fixture')),
          Entry('assets/details.png', [0]),
        ]),
      );

  test('both toolbar surfaces can reuse the same action ID', () {
    expect(decode, returnsNormally);
  });

  test('composer action declarations and package paths are validated', () {
    for (final changes in <Map<String, Object?>>[
      {
        'requiredCapabilities': ['chat.composerActions'],
      },
      {
        'chatComposerActions': [...chat, ...chat],
      },
      {
        'chatComposerActions': [
          {'id': 'details', 'label': 'two\nlines'},
        ],
      },
      for (final icon in [
        null,
        '../details.png',
        'assets/../assets/details.png',
        'https://example.invalid/details.png',
        'assets/missing.png',
      ])
        {
          'groupComposerActions': [
            {'id': 'details', 'label': '群聊信息', 'icon': icon},
          ],
        },
    ]) {
      expect(() => decode(changes), throwsFormatException, reason: '$changes');
    }
  });
}
