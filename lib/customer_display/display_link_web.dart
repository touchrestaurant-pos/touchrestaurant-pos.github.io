// The browser version has no second window.
const supported = false;
bool isEnabled() => false;
Future<void> setEnabled(bool on) async {}
Future<void> startIfEnabled() async {}
Future<void> open() async {}
bool get running => false;
void send(Map<String, dynamic> state) {}
