import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skytide/chat_plugin_toolbar.dart';
import 'package:skytide/plugin_composer_action.dart';
import 'package:skytide/plugin_service.dart';
import 'package:skytide/plugin_system.dart';
import 'package:skytide/theme.dart';

class _ToolbarService extends Fake implements PluginService {
  @override
  final ValueNotifier<int> composerRevision = ValueNotifier(0);
  final pack = TidePluginPackage({'id': 'skytide.test'}, Directory('.'));
  final clicks = <(String, PluginComposerTarget)>[];
  bool enabled = true;

  @override
  Future<List<PluginComposerButton>> composerActions(
    PluginComposerTarget target, {
    bool initializeRuntime = false,
  }) async {
    if (!enabled) return [];
    return [
      if (target.botId != null)
        (
          pack: pack,
          action: const PluginComposerAction('details', '私聊按钮', null),
        )
      else
        for (var i = 1; i <= 8; i++)
          (
            pack: pack,
            action: PluginComposerAction('details_$i', '群聊按钮 $i', null),
          ),
    ];
  }

  @override
  Future<String?> runComposerAction(
    PluginComposerButton button,
    PluginComposerTarget target,
  ) async {
    clicks.add((button.action.id, target));
    return null;
  }
}

void main() {
  testWidgets(
    'plugin islands scroll, dispatch to their room, and disappear on disable',
    (tester) async {
      final service = _ToolbarService();
      final palette = TideTheme();
      addTearDown(service.composerRevision.dispose);
      addTearDown(palette.dispose);
      const privateRoom = (botId: 'bot-1', groupId: null);
      const groupRoom = (botId: null, groupId: 1);
      Widget screen(PluginComposerTarget target) => SkyTideThemeProvider(
        theme: palette,
        child: MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 320,
              child: ChatPluginToolbar(
                service: service,
                target: target,
                trailing: target.groupId == null ? null : const Text('停止回复'),
              ),
            ),
          ),
        ),
      );

      await tester.pumpWidget(screen(privateRoom));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.power_rounded), findsOneWidget);
      await tester.tap(find.text('私聊按钮'));
      await tester.pumpAndSettle();
      expect(service.clicks.single, ('details', privateRoom));

      await tester.pumpWidget(screen(groupRoom));
      await tester.pumpAndSettle();
      expect(find.text('私聊按钮'), findsNothing);
      expect(find.text('停止回复').hitTestable(), findsOneWidget);
      final scroll = find.byType(SingleChildScrollView);
      for (var i = 0; i < 8; i++) {
        if (find.text('群聊按钮 8').hitTestable().evaluate().isNotEmpty) break;
        await tester.drag(scroll, const Offset(-190, 0));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('群聊按钮 8'));
      await tester.pumpAndSettle();
      expect(service.clicks.last, ('details_8', groupRoom));
      expect(find.text('停止回复').hitTestable(), findsOneWidget);

      service.enabled = false;
      service.composerRevision.value++;
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.power_rounded), findsNothing);
      expect(find.text('停止回复'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
