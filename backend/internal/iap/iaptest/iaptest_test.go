package iaptest

import (
	"errors"
	"testing"
)

func TestMustPanicsOnError(t *testing.T) {
	if got := must(7, nil); got != 7 {
		t.Fatal(got)
	}
	defer func() {
		if r := recover(); r == nil || r.(error).Error() != "fixture broke" {
			t.Fatalf("recovered %v", r)
		}
	}()
	must(0, errors.New("fixture broke"))
}
