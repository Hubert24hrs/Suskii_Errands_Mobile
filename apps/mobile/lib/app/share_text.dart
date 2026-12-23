import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const MethodChannel _channel = MethodChannel('suskii/share');

/// Opens the phone's share sheet with [text] (`MainActivity`). False where
/// there is none to open, iOS among them for now: copy the text instead.
Future<bool> shareText(String text) async {
  if (kIsWeb) return false;
  try {
    return await _channel.invokeMethod<bool>('text', text) ?? false;
  } on MissingPluginException {
    return false;
  } on PlatformException {
    return false;
  }
}
