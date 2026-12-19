package store_test

import (
	"context"
	"reflect"
	"strings"
	"testing"

	"github.com/solotubeapp/solo-tube/backend/internal/testutil"
)

// argFor builds argument number pos of type t for a call that must reach the
// database: contexts are live; strings, numbers, slices and maps are non-empty and
// ids differ between parameters (empty, zero or equal input often returns early
// without a query); everything else is its zero value.
func argFor(ctx context.Context, t reflect.Type, pos int) reflect.Value {
	switch {
	case t == reflect.TypeFor[context.Context]():
		return reflect.ValueOf(ctx)
	case t.Kind() == reflect.String:
		return reflect.ValueOf("x").Convert(t)
	case t.Kind() >= reflect.Int && t.Kind() <= reflect.Float64:
		return reflect.ValueOf(1).Convert(t)
	case t.Kind() == reflect.Array && t.Elem().Kind() == reflect.Uint8: // uuid.UUID
		a := reflect.New(t).Elem()
		a.Index(0).SetUint(uint64(pos + 1))
		return a
	case t.Kind() == reflect.Slice:
		s := reflect.MakeSlice(t, 1, 1)
		s.Index(0).Set(argFor(ctx, t.Elem(), pos))
		return s
	case t.Kind() == reflect.Map:
		m := reflect.MakeMap(t)
		m.SetMapIndex(argFor(ctx, t.Key(), pos), argFor(ctx, t.Elem(), pos))
		return m
	case t.Kind() == reflect.Pointer && t.Elem().Kind() != reflect.Struct:
		p := reflect.New(t.Elem())
		p.Elem().Set(argFor(ctx, t.Elem(), pos))
		return p
	default:
		return reflect.Zero(t)
	}
}

// Every store method reports a database that is gone as an error: none panics and
// none pretends to have succeeded.
func TestEveryMethodFailsWithoutDatabase(t *testing.T) {
	env := testutil.DB(t)
	env.Pool.Close()
	ctx := context.Background()
	st := reflect.ValueOf(env.Store)
	errType := reflect.TypeFor[error]()
	var silent []string
	for i := range st.NumMethod() {
		m, name := st.Method(i), st.Type().Method(i).Name
		mt := m.Type()
		lastErr := mt.NumOut() > 0 && mt.Out(mt.NumOut()-1) == errType
		if !lastErr || mt.IsVariadic() {
			continue
		}
		args := make([]reflect.Value, mt.NumIn())
		for j := range args {
			args[j] = argFor(ctx, mt.In(j), j)
		}
		t.Run(name, func(t *testing.T) {
			defer func() {
				if r := recover(); r != nil {
					t.Fatalf("panicked: %v", r)
				}
			}()
			out := m.Call(args)
			err, _ := out[len(out)-1].Interface().(error)
			if err == nil {
				silent = append(silent, name)
			}
		})
	}
	if len(silent) > 0 {
		t.Errorf("succeeded without a database: %s", strings.Join(silent, ", "))
	}
}
