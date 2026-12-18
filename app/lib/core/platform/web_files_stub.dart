import 'dart:typed_data';

/// Not in a browser: the caller uses the system share sheet instead.
Future<bool> webShareFile({required Uint8List bytes, required String name, required String mime, required String title, required String text}) async => false;

/// Not in a browser.
bool webDownload(Uint8List bytes, {required String name, required String mime}) => false;
