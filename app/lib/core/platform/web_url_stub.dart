/// The address the web app is served from (its `<base href>`); null off the web.
Uri? appBaseUri() => null;

/// Rewrites an old hash link (`/#/words`) to its path form; nothing to do off the web.
void redirectLegacyHashUrl() {}
