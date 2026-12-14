import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

Future<void> withLibraryViewLock(String key, Future<void> Function() write) async {
  final locks = web.window.navigator.getProperty<web.LockManager?>('locks'.toJS);
  if (locks == null) {
    return write();
  }

  await locks.request(key, ((web.Lock _) => write().toJS).toJS).toDart;
}
