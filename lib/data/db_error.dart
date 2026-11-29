import 'dart:async';

import '../platform/error_log.dart';
import 'db_profiles.dart';

/// The message to show when a server call fails.
///
/// In cloud mode a failure almost always means no internet, so [cloudText] is shown.
/// On a local store database the internet is irrelevant, so this says what really
/// went wrong: the database could not be reached, or the database refused the change
/// (with its reason).
String dbErrorText(Object e, String cloudText) {
  ErrorLog.record(e, StackTrace.current);
  if (!DbProfiles.isPostgres) return cloudText;
  var detail = '$e';
  try {
    final m = (e as dynamic).message;
    if (m is String && m.isNotEmpty) detail = m;
  } catch (_) {}
  final t = '$e';
  final network = e is TimeoutException ||
      t.contains('SocketException') ||
      t.contains('Connection') ||
      t.contains('connection') ||
      t.contains('not connected');
  if (network) return 'Could not reach the store database. Check the connection and try again.';
  return 'Could not complete this: $detail';
}
