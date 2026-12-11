import 'package:flutter/material.dart';

import '../models.dart';
import '../storage.dart';
import '../ui_common.dart';
import 'camera_settings_screen.dart';
import 'capture_settings_screen.dart';
import 'events_screen.dart' show fmtDate;
import 'launch_check_screen.dart';
import 'layouts_screen.dart';
import 'print_setup_screen.dart';
import 'welcome_editor_screen.dart';

/// Guided setup: Event → Layout → Welcome → Camera → Print → Capture & consent → Check & Launch,
/// with a step bar and Back / Next on every page. Each step is the normal settings screen.
class GuidedSetupScreen extends StatefulWidget {
  final BoothEvent event;
  final int start;
  const GuidedSetupScreen({super.key, required this.event, this.start = 0});
  @override
  State<GuidedSetupScreen> createState() => _GuidedSetupScreenState();
}

class _GuidedSetupScreenState extends State<GuidedSetupScreen> {
  static const steps = ['Event', 'Layout', 'Welcome', 'Camera', 'Print', 'Capture & consent', 'Check & Launch'];
  late int step = widget.start.clamp(0, steps.length - 1);
  BoothEvent get e => widget.event;

  Future<void> _go(int i) async {
    await EventStore.instance.save();
    if (mounted) setState(() => step = i.clamp(0, steps.length - 1));
  }

  Widget _eventStep() => ListView(padding: const EdgeInsets.all(16), children: [
        TextFormField(
          initialValue: e.name,
          decoration: const InputDecoration(labelText: 'Event name'),
          onChanged: (v) => e.name = v.trim().isEmpty ? e.name : v.trim(),
        ),
        const SizedBox(height: 8),
        TextFormField(
          initialValue: e.venue,
          decoration: const InputDecoration(labelText: 'Venue'),
          onChanged: (v) => e.venue = v.trim(),
        ),
        const SizedBox(height: 12),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.event, color: brandOrange),
          title: Text('Date: ${fmtDate(e.date)}'),
          trailing: OutlinedButton(
            onPressed: () async {
              final d = await showDatePicker(context: context, initialDate: e.date, firstDate: DateTime(2024), lastDate: DateTime(2035));
              if (d != null) setState(() => e.date = d);
            },
            child: const Text('Change'),
          ),
        ),
        const SizedBox(height: 12),
        const Text('Next: choose the photo layout, then the welcome screen, camera and printer. '
            'Everything can be changed later from the event page.',
            style: TextStyle(color: Colors.white60)),
      ]);

  Widget _page() => switch (step) {
        0 => _eventStep(),
        1 => LayoutsScreen(event: e),
        2 => WelcomeEditorScreen(event: e),
        3 => CameraSettingsScreen(event: e),
        4 => PrintSetupScreen(event: e),
        5 => CaptureSettingsScreen(event: e),
        _ => LaunchCheckScreen(event: e, embedded: true),
      };

  @override
  Widget build(BuildContext context) {
    return PopScope(
      onPopInvokedWithResult: (_, _) => EventStore.instance.save(),
      child: Scaffold(
        appBar: AppBar(title: Text('Set up · ${e.name}')),
        body: Column(children: [
          StepBar(steps: steps, current: step, onTap: _go),
          const Divider(height: 1),
          Expanded(child: KeyedSubtree(key: ValueKey(step), child: _page())),
        ]),
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Row(children: [
              OutlinedButton.icon(
                onPressed: step == 0 ? null : () => _go(step - 1),
                icon: const Icon(Icons.chevron_left),
                label: const Text('Back'),
              ),
              const Spacer(),
              Text('${step + 1} / ${steps.length}', style: const TextStyle(color: Colors.white54)),
              const Spacer(),
              if (step < steps.length - 1)
                FilledButton.icon(
                  onPressed: () => _go(step + 1),
                  icon: const Icon(Icons.chevron_right),
                  label: const Text('Next'),
                )
              else
                OutlinedButton(
                  onPressed: () async {
                    await EventStore.instance.save();
                    if (context.mounted) Navigator.pop(context);
                  },
                  child: const Text('Done'),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}
