/// The path address for an old hash route (`#/watch/abc?t=12` on [base]
/// `https://host/` gives `https://host/watch/abc?t=12`), or null when [hash] is
/// not a hash route.
Uri? legacyHashTarget(String hash, Uri base) {
  if (!hash.startsWith('#/')) return null;
  return base.removeFragment().resolve(hash.substring(2));
}
