// Package ids generates identifiers.
package ids

import "github.com/google/uuid"

// New returns a time-ordered UUID v7 (index-friendly, sortable by creation time).
func New() uuid.UUID { return uuid.Must(uuid.NewV7()) }
