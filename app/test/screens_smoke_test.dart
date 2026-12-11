import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:octosnap_booth/models.dart';
import 'package:octosnap_booth/screens/capture_settings_screen.dart';
import 'package:octosnap_booth/screens/event_home_screen.dart';
import 'package:octosnap_booth/screens/events_screen.dart';
import 'package:octosnap_booth/screens/layout_editor_screen.dart';
import 'package:octosnap_booth/screens/print_setup_screen.dart';

/// Build 11 settings screens open without layout errors (phone + desktop sizes).
void main() {
  BoothEvent ev() => BoothEvent(id: '1', name: 'Smoke', date: DateTime(2026, 12, 11), layout: PhotoLayout.twoMagnets());

  for (final size in const [Size(400, 860), Size(1366, 900)]) {
    final screens = <String, Widget Function()>{
      'events': () => const EventsScreen(),
      'event hub': () => EventHomeScreen(event: ev()),
      'print setup': () => PrintSetupScreen(event: ev()),
      'capture': () => CaptureSettingsScreen(event: ev()),
      'layout editor': () => LayoutEditorScreen(event: ev()),
    };
    for (final s in screens.entries) {
      testWidgets('${s.key} @ ${size.width.toInt()}', (t) async {
        t.view.physicalSize = size;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        await t.pumpWidget(MaterialApp(theme: ThemeData.dark(), home: s.value()));
        await t.pump(const Duration(milliseconds: 100));
        expect(t.takeException(), isNull);
      });
    }
  }

  for (final size in const [Size(400, 860), Size(1366, 900)]) {
    testWidgets('layout editor: add QR + text, props panel @ ${size.width.toInt()}', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final e = ev();
      await t.pumpWidget(MaterialApp(theme: ThemeData.dark(), home: LayoutEditorScreen(event: e)));
      await t.ensureVisible(find.text('QR'));
      await t.pump();
      await t.tap(find.text('QR'));
      await t.pump();
      expect(e.layout.elements.last.type, ElementType.qr);
      if (size.width < 900) {
        await t.ensureVisible(find.text('More'));
        await t.pump();
        await t.tap(find.text('More'));
        await t.pump();
      }
      expect(find.text('QR code'), findsOneWidget);
      await t.tap(find.text('Centre').first);
      await t.pump();
      final textChip = find.widgetWithText(ActionChip, 'Text');
      await t.ensureVisible(textChip);
      await t.pump();
      await t.tap(textChip);
      await t.pump();
      expect(e.layout.elements.last.type, ElementType.text);
      expect(t.takeException(), isNull);
    });

    testWidgets('new event dialog @ ${size.width.toInt()}', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(theme: ThemeData.dark(), home: const EventsScreen()));
      await t.tap(find.text('New event'));
      await t.pumpAndSettle();
      expect(find.text('Launch now'), findsOneWidget);
      await t.tap(find.text('Blank'));
      await t.pump();
      expect(t.takeException(), isNull);
    });
  }
}
