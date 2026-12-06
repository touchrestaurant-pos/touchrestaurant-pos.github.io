import 'package:flutter/material.dart';

import '../customer_display/display_link.dart';
import '../data/local_store.dart';
import '../platform/window_mode.dart';
import '../widgets/touch_keyboard.dart';
import '../theme.dart';
import '../modules/floor_plan.dart';

/// Settings: does this PC have a customer-facing screen? (This PC only.)
class CustomerDisplayCard extends StatefulWidget {
  const CustomerDisplayCard({super.key});

  @override
  State<CustomerDisplayCard> createState() => _CustomerDisplayCardState();
}

class _CustomerDisplayCardState extends State<CustomerDisplayCard> {
  bool _busy = false;

  Future<void> _toggle(bool on) async {
    setState(() => _busy = true);
    await CustomerDisplay.instance.setEnabled(on);
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final d = CustomerDisplay.instance;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Customer display', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          const Text(
              'Shows the customer what they are buying and the total on a second screen. '
              'This is a setting for this PC only, so tills without a second screen are not affected.',
              style: TextStyle(color: Brand.muted)),
          const SizedBox(height: 8),
          if (!d.supported)
            const Text('The customer display is only available in the Windows till app.',
                style: TextStyle(color: Brand.muted))
          else ...[
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: d.enabled,
              onChanged: _busy ? null : _toggle,
              title: const Text('This PC has a customer display'),
              subtitle: const Text('It opens on the second screen whenever the till starts.'),
            ),
            Wrap(spacing: 12, children: [
              OutlinedButton.icon(
                onPressed: d.enabled && !_busy
                    ? () async {
                        await d.open();
                        if (mounted) setState(() {});
                      }
                    : null,
                icon: const Icon(Icons.tv),
                label: const Text('Show it now'),
              ),
            ]),
            const SizedBox(height: 8),
            const Text(
                'Plug the second screen in and set Windows to "Extend these displays". The customer window '
                'fills the screen that is not your main one. If you only have one screen it opens as a small window. '
                'On the customer window, Esc leaves full screen (it asks first) and F11 goes back. Close it with Alt+F4.',
                style: TextStyle(color: Brand.muted, fontSize: 12)),
          ],
        ]),
      ),
    );
  }
}

/// Settings: full screen and the on-screen keyboard for a touch-screen till. (This PC only.)
class TillScreenCard extends StatefulWidget {
  const TillScreenCard({super.key});

  @override
  State<TillScreenCard> createState() => _TillScreenCardState();
}

class _TillScreenCardState extends State<TillScreenCard> {
  @override
  Widget build(BuildContext context) {
    final w = WindowMode.instance;
    final startFull = LocalStore.getMeta('start_full_screen') != false;
    final osk = TouchKeyboard.instance.mode;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('This till: screen and keyboard', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          const Text('Settings for this PC only, for touch-screen tills.', style: TextStyle(color: Brand.muted)),
          if (w.supported) ...[
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: startFull,
              onChanged: (v) async {
                await LocalStore.setMeta('start_full_screen', v);
                setState(() {});
              },
              title: const Text('Open full screen'),
              subtitle: const Text('No title bar or taskbar, so staff cannot close or move the till by accident. '
                  'Esc leaves full screen (it asks first); F11 goes back.'),
            ),
            ListenableBuilder(
              listenable: w,
              builder: (context, _) => OutlinedButton.icon(
                onPressed: () => w.fullScreen ? w.confirmLeave() : w.set(true, target: 'current'),
                icon: Icon(w.fullScreen ? Icons.fullscreen_exit : Icons.fullscreen),
                label: Text(w.fullScreen ? 'Leave full screen now' : 'Full screen now'),
              ),
            ),
            const SizedBox(height: 16),
          ],
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: waiterPhone,
            onChanged: (v) async {
              await LocalStore.setMeta('waiter_phone', v);
              setState(() {});
            },
            title: const Text('Waiter device'),
            subtitle: const Text('For a phone or tablet carried by a waiter: the till opens on the floor plan (Floor plan module) '
                'and goes back to it after each order. Orders go to the kitchen over the store Wi-Fi - no internet needed.'),
          ),
          const SizedBox(height: 8),
          const Text('On-screen keyboard', style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'auto', label: Text('When a box is tapped by finger')),
              ButtonSegment(value: 'always', label: Text('Always')),
              ButtonSegment(value: 'off', label: Text('Off')),
            ],
            selected: {osk},
            onSelectionChanged: (v) async {
              await TouchKeyboard.instance.setMode(v.first);
              setState(() {});
            },
          ),
          const SizedBox(height: 6),
          const Text(
              'The keyboard is part of the app, so it works even when the Windows touch keyboard does not pop up. '
              'Boxes for amounts and phone numbers get a number pad.',
              style: TextStyle(color: Brand.muted, fontSize: 12)),
        ]),
      ),
    );
  }
}
