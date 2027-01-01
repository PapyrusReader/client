import 'dart:io';

import 'package:flutter/services.dart';

// A local network can reach a self-hosted server without public internet.
Future<bool> deviceIsOffline() async {
  if (Platform.isAndroid) {
    try {
      return await const MethodChannel('papyrus/network').invokeMethod<bool>('isOffline') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  try {
    return (await NetworkInterface.list()).isEmpty;
  } on SocketException {
    return false;
  } on UnsupportedError {
    return false;
  }
}
