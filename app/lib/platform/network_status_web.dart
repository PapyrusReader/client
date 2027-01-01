import 'package:web/web.dart' as web;

Future<bool> deviceIsOffline() async => !web.window.navigator.onLine;
