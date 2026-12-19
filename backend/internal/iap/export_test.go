package iap

import "time"

// AgeKeysForTest makes the cached key set (and the last fetch attempt) look d older.
func AgeKeysForTest(v *PushVerifier, d time.Duration) {
	v.mu.Lock()
	defer v.mu.Unlock()
	v.fetched = v.fetched.Add(-d)
	v.tried = v.tried.Add(-d)
}
