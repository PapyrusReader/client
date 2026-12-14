import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

Future<void> withLibraryViewLock(String key, Future<void> Function() write) async {
  final locks = web.window.navigator.getProperty<web.LockManager?>('locks'.toJS);
  if (locks == null) {
    return write();
  }

  // Keep the original Dart error and stack when the browser releases the lock.
  late Future<void> result;
  JSPromise run(web.Lock _) {
    result = write();
    return result.catchError((Object _) {}).toJS;
  }

  await locks.request(key, run.toJS).toDart;
  await result;
}
