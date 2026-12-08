import 'dart:ffi';
import 'dart:io';

/// When this PC last started (Windows only), or null when it cannot be told.
DateTime? systemBootTime() {
  try {
    if (!Platform.isWindows) return null;
    final ticks = DynamicLibrary.open('kernel32.dll')
        .lookupFunction<Uint64 Function(), int Function()>('GetTickCount64')();
    return DateTime.now().subtract(Duration(milliseconds: ticks));
  } catch (_) {
    return null;
  }
}
