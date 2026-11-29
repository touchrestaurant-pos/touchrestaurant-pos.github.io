import 'package:flutter/material.dart';

import '../customer_display/display_link.dart';
import '../theme.dart';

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
                'Close it with Alt+F4.',
                style: TextStyle(color: Brand.muted, fontSize: 12)),
          ],
        ]),
      ),
    );
  }
}
