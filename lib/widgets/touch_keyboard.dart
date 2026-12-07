import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../data/local_store.dart';
import '../theme.dart';

/// An on-screen keyboard for touch-screen tills, built into the app so it never depends on the
/// Windows touch keyboard popping up. It opens at the bottom of the window when a text box is
/// tapped with a finger (or always / never, set per PC in Settings › This till) and types into
/// whichever text box has focus. Number boxes get a number pad.
class TouchKeyboard extends ChangeNotifier {
  TouchKeyboard._();
  static final instance = TouchKeyboard._();

  PointerDeviceKind? _lastKind;
  EditableTextState? _target;
  EditableTextState? get target => (_target != null && _target!.mounted) ? _target : null;

  /// 'auto' (when a box is tapped with a finger), 'always' or 'off'. This PC only.
  String get mode => (LocalStore.getMeta('osk_mode') as String?) ?? 'auto';
  Future<void> setMode(String m) async {
    await LocalStore.setMeta('osk_mode', m);
    _onFocus();
  }

  void start() {
    GestureBinding.instance.pointerRouter.addGlobalRoute((e) {
      if (e is PointerDownEvent) _lastKind = e.kind;
    });
    FocusManager.instance.addListener(_onFocus);
  }

  void _onFocus() {
    final focus = FocusManager.instance.primaryFocus;
    final st = focus?.context?.findAncestorStateOfType<EditableTextState>();
    EditableTextState? next;
    if (st != null && st.widget.focusNode == focus && !st.widget.readOnly) {
      final m = mode;
      if (m == 'always' || (m == 'auto' && _lastKind == PointerDeviceKind.touch)) next = st;
    }
    if (next != _target) {
      _target = next;
      notifyListeners();
    }
  }

  void hide() => FocusManager.instance.primaryFocus?.unfocus();
}

/// Put around the whole app (MaterialApp.builder). The app shrinks to make room for the
/// keyboard, so dialogs and the till stay usable above it.
class TouchKeyboardHost extends StatelessWidget {
  const TouchKeyboardHost({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: TouchKeyboard.instance,
      builder: (context, _) {
        final t = TouchKeyboard.instance.target;
        return Column(children: [
          Expanded(child: child),
          if (t != null) _KeyboardPanel(key: ValueKey(t), target: t),
        ]);
      },
    );
  }
}

class _KeyboardPanel extends StatefulWidget {
  const _KeyboardPanel({super.key, required this.target});
  final EditableTextState target;

  @override
  State<_KeyboardPanel> createState() => _KeyboardPanelState();
}

class _KeyboardPanelState extends State<_KeyboardPanel> {
  bool _shift = false;
  bool _symbols = false;
  Timer? _repeat;

  static Color get _bg => Brand.navyDark;
  static Color get _key => Brand.tint;
  static Color get _dark => Color.lerp(Brand.navy, Colors.white, 0.14)!;
  static Color get _gold => Brand.gold;

  EditableTextState get t => widget.target;

  bool get _numeric {
    final k = t.widget.keyboardType;
    return k.index == TextInputType.number.index || k.index == TextInputType.phone.index;
  }

  bool get _phone => t.widget.keyboardType.index == TextInputType.phone.index;
  bool get _multiline => (t.widget.maxLines ?? 2) > 1;

  @override
  void dispose() {
    _repeat?.cancel();
    super.dispose();
  }

  TextSelection _sel(TextEditingValue v) =>
      v.selection.isValid ? v.selection : TextSelection.collapsed(offset: v.text.length);

  void _insert(String s) {
    if (!t.mounted) return;
    final v = t.textEditingValue;
    final sel = _sel(v);
    final text = v.text.replaceRange(sel.start, sel.end, s);
    t.userUpdateTextEditingValue(
        TextEditingValue(text: text, selection: TextSelection.collapsed(offset: sel.start + s.length)),
        SelectionChangedCause.keyboard);
    if (_shift) setState(() => _shift = false);
  }

  void _backspace() {
    if (!t.mounted) return;
    final v = t.textEditingValue;
    final sel = _sel(v);
    if (!sel.isCollapsed) {
      _set(v.text.replaceRange(sel.start, sel.end, ''), sel.start);
      return;
    }
    if (sel.start == 0) return;
    final before = v.text.substring(0, sel.start).characters.skipLast(1).toString();
    _set(before + v.text.substring(sel.start), before.length);
  }

  void _set(String text, int caret) => t.userUpdateTextEditingValue(
      TextEditingValue(text: text, selection: TextSelection.collapsed(offset: caret)),
      SelectionChangedCause.keyboard);

  void _enter() {
    if (!t.mounted) return;
    if (_multiline) {
      _insert('\n');
    } else {
      t.performAction(t.widget.textInputAction ?? TextInputAction.done);
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final keyH = (size.height * 0.072).clamp(44.0, 66.0);
    final maxW = _numeric ? 520.0 : 1100.0;
    // Taps on the keyboard count as taps on the text box, so it keeps its focus.
    return TextFieldTapRegion(
      child: ExcludeFocus(
        child: Material(
          color: _bg,
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 10),
              child: Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxW),
                  child: _numeric ? _numPad(keyH) : _letters(keyH),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _row(List<Widget> keys) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(children: keys),
      );

  Widget _k(String label, double h,
      {VoidCallback? onTap, int flex = 2, Color? bg, Color? fg, IconData? icon, bool repeat = false}) {
    final tap = onTap ?? () => _insert(label);
    final color = bg ?? _key;
    return Expanded(
      flex: flex,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3),
        child: GestureDetector(
          onLongPressStart: repeat
              ? (_) => _repeat = Timer.periodic(const Duration(milliseconds: 70), (_) => tap())
              : null,
          onLongPressEnd: repeat ? (_) => _repeat?.cancel() : null,
          child: Material(
            color: color,
            borderRadius: BorderRadius.circular(8),
            child: InkWell(
              canRequestFocus: false,
              borderRadius: BorderRadius.circular(8),
              onTap: tap,
              child: SizedBox(
                height: h,
                child: Center(
                  child: icon != null
                      ? Icon(icon, color: fg ?? Brand.navyDark, size: h * 0.42)
                      : Text(label,
                          style: TextStyle(
                              color: fg ?? Brand.navyDark,
                              fontSize: label.length > 1 ? h * 0.3 : h * 0.42,
                              fontWeight: FontWeight.w700)),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _backKey(double h, {int flex = 3}) =>
      _k('', h, onTap: _backspace, flex: flex, bg: _dark, fg: Colors.white, icon: Icons.backspace_outlined, repeat: true);
  Widget _hideKey(double h, {int flex = 3}) => _k('', h,
      onTap: TouchKeyboard.instance.hide, flex: flex, bg: _dark, fg: Colors.white, icon: Icons.keyboard_hide_outlined);
  Widget _enterKey(double h, {int flex = 4}) => _k(_multiline ? 'New line' : 'Enter', h,
      onTap: _enter, flex: flex, bg: _gold, fg: const Color(0xFF1A1300));

  Widget _numPad(double h) {
    Widget n(String d) => _k(d, h, flex: 3);
    return Column(mainAxisSize: MainAxisSize.min, children: [
      _row([n('1'), n('2'), n('3'), _backKey(h)]),
      _row([n('4'), n('5'), n('6'), _hideKey(h)]),
      _row([n('7'), n('8'), n('9'), _k('', h, flex: 3, bg: _bg, onTap: () {})]),
      _row([n(_phone ? '+' : '.'), n('0'), n('00'), _enterKey(h, flex: 3)]),
    ]);
  }

  Widget _letters(double h) {
    String c(String s) => _shift ? s.toUpperCase() : s;
    List<Widget> keys(String chars) => [for (final ch in chars.split('')) _k(c(ch), h)];
    if (_symbols) {
      return Column(mainAxisSize: MainAxisSize.min, children: [
        _row(keys('1234567890')),
        _row(keys('@#&*()-_+=')),
        _row([...keys('/:;\'"!?,%'), _backKey(h)]),
        _row([
          _k('ABC', h, flex: 3, bg: _dark, fg: Colors.white, onTap: () => setState(() => _symbols = false)),
          _k('R', h),
          _k('space', h, flex: 9, onTap: () => _insert(' ')),
          _k('.', h),
          _hideKey(h),
          _enterKey(h),
        ]),
      ]);
    }
    return Column(mainAxisSize: MainAxisSize.min, children: [
      _row(keys('1234567890')),
      _row(keys('qwertyuiop')),
      _row([const Spacer(), ...keys('asdfghjkl'), const Spacer()]),
      _row([
        _k('', h,
            flex: 3,
            bg: _shift ? _gold : _dark,
            fg: _shift ? const Color(0xFF1A1300) : Colors.white,
            icon: Icons.arrow_upward,
            onTap: () => setState(() => _shift = !_shift)),
        ...keys('zxcvbnm'),
        _backKey(h),
      ]),
      _row([
        _k('?123', h, flex: 3, bg: _dark, fg: Colors.white, onTap: () => setState(() => _symbols = true)),
        _k('@', h),
        _k('space', h, flex: 9, onTap: () => _insert(' ')),
        _k('.', h),
        _hideKey(h),
        _enterKey(h),
      ]),
    ]);
  }
}
