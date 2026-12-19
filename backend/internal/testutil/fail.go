package testutil

import (
	"context"
	"fmt"
	"strings"
)

// Fault injection on the test database. Each helper swaps a table for a view or adds a
// trigger, so the code under test runs its real SQL and meets a real Postgres error.

// Exec runs SQL on the test database and fails the test on error.
func (e *Env) Exec(sql string, args ...any) {
	e.t.Helper()
	_, err := e.Pool.Exec(context.Background(), sql, args...)
	Must(e.t, err)
}

// FailQuery makes only the statements whose text matches the SQL LIKE pattern fail
// when they read table, so a test can break one of several queries on the same table.
func (e *Env) FailQuery(table, like string) (restore func()) {
	e.t.Helper()
	return e.FailQueryAfter(table, like, 0)
}

// FailQueryAfter is FailQuery letting the first skip matching statements through. The
// table is swapped for an updatable view over it whose check runs once per use of the
// table in a statement; statements are counted once each (by their start time).
func (e *Env) FailQueryAfter(table, like string, skip int) (restore func()) {
	e.t.Helper()
	e.Exec(`CREATE TABLE IF NOT EXISTS test_fail_state (stmt timestamptz, n int)`)
	e.Exec(`DELETE FROM test_fail_state`)
	e.Exec(`INSERT INTO test_fail_state VALUES (NULL, 0)`)
	e.Exec(`CREATE OR REPLACE FUNCTION test_fail_count() RETURNS int LANGUAGE plpgsql VOLATILE AS $$
		DECLARE cnt int;
		BEGIN
			UPDATE test_fail_state s SET n = s.n + 1, stmt = statement_timestamp() WHERE s.stmt IS DISTINCT FROM statement_timestamp();
			SELECT s.n INTO cnt FROM test_fail_state s;
			RETURN cnt;
		END $$`)
	e.Exec(`CREATE OR REPLACE FUNCTION test_fail_query(pat text, skip int) RETURNS boolean LANGUAGE plpgsql STABLE AS $$
		BEGIN
			IF current_query() ILIKE pat AND test_fail_count() > skip THEN RAISE EXCEPTION 'injected failure'; END IF;
			RETURN true;
		END $$`)
	e.Exec(`ALTER TABLE ` + table + ` RENAME TO ` + table + `_real`)
	e.Exec(fmt.Sprintf(`CREATE VIEW %s AS SELECT * FROM %s_real WHERE test_fail_query(%s, %d)`, table, table, QuoteLiteral(like), skip))
	return func() {
		e.Exec(`DROP VIEW ` + table)
		e.Exec(`ALTER TABLE ` + table + `_real RENAME TO ` + table)
	}
}

// FailRows makes every read of table fail when it reaches a row matching the SQL
// condition (e.g. "lang = 'vi'").
func (e *Env) FailRows(table, cond string) (restore func()) {
	e.t.Helper()
	e.Exec(`CREATE OR REPLACE FUNCTION test_fail_row() RETURNS boolean LANGUAGE plpgsql AS $$
		BEGIN RAISE EXCEPTION 'injected failure'; END $$`)
	e.Exec(`ALTER TABLE ` + table + ` RENAME TO ` + table + `_real`)
	e.Exec(`CREATE VIEW ` + table + ` AS SELECT * FROM ` + table + `_real WHERE CASE WHEN ` + cond + ` THEN test_fail_row() ELSE true END`)
	return func() {
		e.Exec(`DROP VIEW ` + table)
		e.Exec(`ALTER TABLE ` + table + `_real RENAME TO ` + table)
	}
}

// FailWrites makes every write of the given kinds ("INSERT OR UPDATE", "DELETE", ...)
// to table fail; reads still work.
func (e *Env) FailWrites(table, kinds string) (restore func()) {
	e.t.Helper()
	e.Exec(`CREATE OR REPLACE FUNCTION test_fail_write() RETURNS trigger LANGUAGE plpgsql AS $$
		BEGIN RAISE EXCEPTION 'injected failure'; END $$`)
	e.Exec(`CREATE TRIGGER test_fail_write BEFORE ` + kinds + ` ON ` + table + ` FOR EACH ROW EXECUTE FUNCTION test_fail_write()`)
	return func() { e.Exec(`DROP TRIGGER test_fail_write ON ` + table) }
}

// QuoteLiteral quotes s as an SQL string literal.
func QuoteLiteral(s string) string { return "'" + strings.ReplaceAll(s, "'", "''") + "'" }
