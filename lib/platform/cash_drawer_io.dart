import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

// Windows print spooler (winspool.drv): the open-drawer command is sent to the slip printer as raw bytes.
final class _DocInfo1 extends Struct {
  external Pointer<Utf16> docName;
  external Pointer<Utf16> outputFile;
  external Pointer<Utf16> datatype;
}

typedef _OpenN = Int32 Function(Pointer<Utf16>, Pointer<IntPtr>, Pointer<Void>);
typedef _OpenD = int Function(Pointer<Utf16>, Pointer<IntPtr>, Pointer<Void>);
typedef _StartDocN = Uint32 Function(IntPtr, Uint32, Pointer<_DocInfo1>);
typedef _StartDocD = int Function(int, int, Pointer<_DocInfo1>);
typedef _HandleN = Int32 Function(IntPtr);
typedef _HandleD = int Function(int);
typedef _WriteN = Int32 Function(IntPtr, Pointer<Uint8>, Uint32, Pointer<Uint32>);
typedef _WriteD = int Function(int, Pointer<Uint8>, int, Pointer<Uint32>);

/// Sends ESC p (drawer kick) to the named printer. Returns null when it was sent, otherwise a short reason.
Future<String?> sendDrawerPulse(String? printerName, bool pin5) async {
  if (!Platform.isWindows) return 'Opening the drawer from the till works on the Windows app.';
  if (printerName == null || printerName.isEmpty) return 'Choose the slip printer first (Choose printer, below).';
  final name = printerName.toNativeUtf16();
  final handle = calloc<IntPtr>();
  final docName = 'Open drawer'.toNativeUtf16();
  final type = 'RAW'.toNativeUtf16();
  final info = calloc<_DocInfo1>();
  final data = calloc<Uint8>(5);
  final written = calloc<Uint32>();
  var opened = false;
  try {
    final lib = DynamicLibrary.open('winspool.drv');
    final open = lib.lookupFunction<_OpenN, _OpenD>('OpenPrinterW');
    final startDoc = lib.lookupFunction<_StartDocN, _StartDocD>('StartDocPrinterW');
    final startPage = lib.lookupFunction<_HandleN, _HandleD>('StartPagePrinter');
    final write = lib.lookupFunction<_WriteN, _WriteD>('WritePrinter');
    final endPage = lib.lookupFunction<_HandleN, _HandleD>('EndPagePrinter');
    final endDoc = lib.lookupFunction<_HandleN, _HandleD>('EndDocPrinter');
    final close = lib.lookupFunction<_HandleN, _HandleD>('ClosePrinter');

    if (open(name, handle, nullptr) == 0) return 'Could not reach the printer "$printerName".';
    opened = true;
    final h = handle.value;
    info.ref
      ..docName = docName
      ..outputFile = nullptr
      ..datatype = type;
    if (startDoc(h, 1, info) == 0) {
      close(h);
      return 'The printer did not accept the command.';
    }
    startPage(h);
    // ESC p m t1 t2: pulse on drawer pin 2 (m=0) or pin 5 (m=1), 50 ms on, 500 ms off.
    final bytes = [0x1B, 0x70, pin5 ? 1 : 0, 25, 250];
    for (var i = 0; i < 5; i++) {
      data[i] = bytes[i];
    }
    final ok = write(h, data, 5, written) != 0;
    endPage(h);
    endDoc(h);
    close(h);
    opened = false;
    return ok ? null : 'The printer did not take the command.';
  } catch (e) {
    return 'Could not send the command: $e';
  } finally {
    if (opened) {
      // handle already closed on every normal path; nothing else to release
    }
    calloc.free(name);
    calloc.free(handle);
    calloc.free(docName);
    calloc.free(type);
    calloc.free(info);
    calloc.free(data);
    calloc.free(written);
  }
}
