/// No system share sheet from the browser here.
Future<bool> webShare({required String title, required String text, required String url}) async => false;

/// The page's own address (web only).
Uri? pageUri() => null;
