import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Full screen for the Windows till (no title bar, no taskbar) and for the customer display
/// on the second screen. The window itself is changed by the Windows runner
/// (windows/runner/flutter_window.cpp, channel "restopos/window").
///
/// Esc asks before leaving full screen (it never leaves by accident: "Stay full screen" is the
/// default answer). F11 goes back to full screen.
class WindowMode extends ChangeNotifier {
  WindowMode._();
  static final instance = WindowMode._();

  static const _channel = MethodChannel('restopos/window');

  bool get supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  bool _full = false;
  bool get fullScreen => _full;

  /// Where full screen goes: 'primary' (the till), 'secondary' (the customer's screen)
  /// or 'current' (whichever screen the window is on now).
  String _target = 'current';

  GlobalKey<NavigatorState>? _navigator;
  bool _asking = false;

  /// Turns full screen on or off. Returns whether the window is full screen afterwards.
  Future<bool> set(bool on, {String? target}) async {
    if (!supported) return false;
    if (target != null) _target = target;
    try {
      _full = await _channel.invokeMethod<bool>('setFullScreen', {'on': on, 'target': _target}) ?? false;
    } catch (_) {
      // An older runner without the channel: stay as a normal window.
      _full = false;
    }
    notifyListeners();
    return _full;
  }

  /// How many screens Windows reports (1 when unknown).
  Future<int> screens() async {
    if (!supported) return 1;
    try {
      return await _channel.invokeMethod<int>('screenCount') ?? 1;
    } catch (_) {
      return 1;
    }
  }

  /// Listens for Esc (leave, after asking) and F11 (go back to full screen) in this window.
  void installKeys(GlobalKey<NavigatorState> navigator) {
    if (!supported) return;
    _navigator = navigator;
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  bool _onKey(KeyEvent e) {
    if (e is! KeyDownEvent || _asking) return false;
    if (e.logicalKey == LogicalKeyboardKey.f11) {
      if (_full) {
        confirmLeave();
      } else {
        set(true);
      }
      return true;
    }
    if (e.logicalKey != LogicalKeyboardKey.escape || !_full) return false;
    final nav = _navigator?.currentState;
    if (nav == null) return false;
    // A popup, dialog or extra page is open: Esc closes that, as usual.
    if (nav.canPop()) return false;
    // Someone is typing: Esc belongs to the text box (for example, clearing the search).
    final focus = FocusManager.instance.primaryFocus?.context;
    if (focus != null && focus.findAncestorStateOfType<EditableTextState>() != null) return false;
    confirmLeave();
    return true;
  }

  /// Asks before leaving full screen. "Stay full screen" is the default (Enter or Esc keeps it).
  Future<void> confirmLeave() async {
    final ctx = _navigator?.currentContext;
    if (ctx == null || !_full || _asking) return;
    _asking = true;
    final leave = await showDialog<bool>(
      context: ctx,
      builder: (c) => AlertDialog(
        title: const Text('Leave full screen?'),
        content: const Text('The window gets its title bar back and the Windows taskbar shows. '
            'Press F11 to go back to full screen.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Leave full screen')),
          FilledButton(
              autofocus: true,
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Stay full screen')),
        ],
      ),
    );
    _asking = false;
    if (leave == true) await set(false);
  }
}
