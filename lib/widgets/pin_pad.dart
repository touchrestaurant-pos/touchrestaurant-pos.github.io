import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../auth/auth_service.dart';
import '../auth/quick_pin.dart';
import '../data/db_profiles.dart';
import '../data/local_store.dart';
import '../theme.dart';
import 'brand_mark.dart' show initials;

/// Number pad for typing a PIN (touch or keyboard). [onSubmit] returns null when
/// the PIN was accepted (the dialog closes) or a message to show.
Future<void> showPinPad(BuildContext context,
    {required String title, String? subtitle, required Future<String?> Function(String pin) onSubmit}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) => _PinPadDialog(title: title, subtitle: subtitle, onSubmit: onSubmit),
  );
}

class _PinPadDialog extends StatefulWidget {
  const _PinPadDialog({required this.title, this.subtitle, required this.onSubmit});
  final String title;
  final String? subtitle;
  final Future<String?> Function(String pin) onSubmit;

  @override
  State<_PinPadDialog> createState() => _PinPadDialogState();
}

class _PinPadDialogState extends State<_PinPadDialog> {
  String _pin = '';
  String? _error;
  bool _busy = false;
  final _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _press(String d) {
    if (_busy || _pin.length >= 6) return;
    setState(() {
      _pin += d;
      _error = null;
    });
  }

  void _back() {
    if (_busy || _pin.isEmpty) return;
    setState(() => _pin = _pin.substring(0, _pin.length - 1));
  }

  Future<void> _go() async {
    if (_busy) return;
    if (_pin.length < 4) {
      setState(() => _error = 'Your PIN has 4 to 6 digits.');
      return;
    }
    setState(() => _busy = true);
    final err = await widget.onSubmit(_pin);
    if (!mounted) return;
    if (err == null) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _busy = false;
      _pin = '';
      _error = err;
    });
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final ch = e.character;
    if (ch != null && RegExp(r'^[0-9]$').hasMatch(ch)) {
      _press(ch);
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.backspace) {
      _back();
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.enter || e.logicalKey == LogicalKeyboardKey.numpadEnter) {
      _go();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Widget _btn(Widget child, VoidCallback onTap, {Color? color, Color? fg}) => Padding(
        padding: const EdgeInsets.all(5),
        child: Material(
          color: color ?? Brand.navy,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: _busy ? null : onTap,
            child: SizedBox(
              height: 58,
              child: Center(
                child: DefaultTextStyle(
                    style: TextStyle(color: fg ?? Colors.white, fontSize: 24, fontWeight: FontWeight.w700),
                    child: IconTheme(data: IconThemeData(color: fg ?? Colors.white), child: child)),
              ),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    Widget digit(String d) => Expanded(child: _btn(Text(d), () => _press(d)));
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _key,
      child: Dialog(
        insetPadding: const EdgeInsets.all(20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 340),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(widget.title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: Brand.navy)),
              if (widget.subtitle != null)
                Text(widget.subtitle!, textAlign: TextAlign.center, style: const TextStyle(color: Brand.muted)),
              const SizedBox(height: 16),
              Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                for (var i = 0; i < 6; i++)
                  Container(
                    width: 16,
                    height: 16,
                    margin: const EdgeInsets.symmetric(horizontal: 6),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: i < _pin.length ? Brand.navy : Colors.transparent,
                      border: Border.all(color: i < 4 || i < _pin.length ? Brand.navy : Brand.border, width: 2),
                    ),
                  ),
              ]),
              SizedBox(
                height: 40,
                child: Center(
                  child: _busy
                      ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                      : Text(_error ?? '',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Brand.red, fontWeight: FontWeight.w600)),
                ),
              ),
              Row(children: [digit('1'), digit('2'), digit('3')]),
              Row(children: [digit('4'), digit('5'), digit('6')]),
              Row(children: [digit('7'), digit('8'), digit('9')]),
              Row(children: [
                Expanded(
                    child: _btn(const Icon(Icons.backspace_outlined), _back,
                        color: const Color(0xFFE9EDF5), fg: Brand.navy)),
                digit('0'),
                Expanded(child: _btn(const Icon(Icons.arrow_forward), _go, color: Brand.green)),
              ]),
              const SizedBox(height: 6),
              TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Why a PIN is not acceptable, or null when it is fine.
String? pinProblem(String pin) {
  if (!QuickPins.validFormat(pin)) return 'Use 4 to 6 digits only.';
  if (RegExp(r'^(\d)\1+$').hasMatch(pin) || '0123456789'.contains(pin) || '9876543210'.contains(pin)) {
    return 'That PIN is too easy to guess. Choose another.';
  }
  return null;
}

/// Lets the signed-in person choose a PIN for quick sign-in on this device.
/// Returns true when a PIN was saved.
///
/// With [forUid] and [forProfile] a manager sets the PIN for another staff
/// member on this till (store-database mode only).
Future<bool> showSetSignInPinDialog(BuildContext context,
    {String? forUid, Map<String, dynamic>? forProfile}) async {
  final auth = AuthService.instance;
  final uid = forUid ?? auth.currentUserId;
  final profile = forProfile ?? auth.profile;
  if (uid == null || profile == null) return false;
  final other = uid != auth.currentUserId;
  final one = TextEditingController();
  final two = TextEditingController();
  String? error;
  final saved = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => AlertDialog(
        title: Text(other
            ? 'Sign-in PIN for ${profile['full_name'] ?? 'this person'}'
            : (QuickPins.hasPin(uid) ? 'Change my sign-in PIN' : 'Set my sign-in PIN')),
        content: SizedBox(
          width: 380,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
                other
                    ? 'This PIN works on this till only. ${profile['full_name'] ?? 'They'} taps their name on the sign-in screen '
                        'and types the PIN instead of the password. Tell them the PIN; they can change it later from the account menu.'
                    : 'Choose a PIN for this till. Next time, tap your name on the sign-in screen and type the PIN '
                        'instead of your password. Use "Lock till" when you step away.',
                style: const TextStyle(color: Brand.muted)),
            const SizedBox(height: 10),
            TextField(
                controller: one,
                autofocus: true,
                obscureText: true,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                maxLength: 6,
                decoration: const InputDecoration(labelText: 'PIN (4 to 6 digits)', counterText: '')),
            TextField(
                controller: two,
                obscureText: true,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                maxLength: 6,
                decoration: const InputDecoration(labelText: 'Type it again', counterText: '')),
            if (error != null)
              Padding(padding: const EdgeInsets.only(top: 8), child: Text(error!, style: const TextStyle(color: Brand.red))),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              final problem = pinProblem(one.text);
              if (problem != null) {
                set(() => error = problem);
                return;
              }
              if (one.text != two.text) {
                set(() => error = 'The two PINs do not match.');
                return;
              }
              Navigator.pop(ctx, true);
            },
            child: const Text('Save PIN'),
          ),
        ],
      ),
    ),
  );
  if (saved != true) return false;
  String? session;
  if (!DbProfiles.isPostgres && !other) {
    final s = Supabase.instance.client.auth.currentSession;
    if (s != null) session = jsonEncode(s.toJson());
  }
  await QuickPins.setPin(uid, one.text, profile, session: session);
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(other
            ? 'PIN saved for ${profile['full_name'] ?? 'this person'} on this till.'
            : 'PIN saved. Use "Lock till" in the account menu when you step away.')));
  }
  return true;
}

/// A round badge with someone's initials, for the sign-in screen.
class InitialsAvatar extends StatelessWidget {
  const InitialsAvatar(this.name, {super.key, this.size = 44});
  final String name;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: const BoxDecoration(color: Brand.gold, shape: BoxShape.circle),
        child: Text(initials(name),
            style: TextStyle(color: Brand.navy, fontWeight: FontWeight.w800, fontSize: size * 0.38)),
      );
}
