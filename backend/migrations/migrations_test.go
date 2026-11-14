package migrations_test

import (
	"context"
	"testing"

	"github.com/jackc/pgx/v5"

	"github.com/Achno2k/sahyatri/backend/internal/platform/testdb"
)

// Every migration applies on an empty database, rolls all the way back, and applies again.
func TestUpDownUp(t *testing.T) {
	url := testdb.URL(t)
	testdb.Migrate(t, url, "up", 0)
	if n := tableCount(t, url); n != 17 {
		t.Fatalf("after up: %d app tables, want 17", n)
	}
	testdb.Migrate(t, url, "down-to", 0)
	if n := tableCount(t, url); n != 0 {
		t.Fatalf("after down: %d app tables left", n)
	}
	testdb.Migrate(t, url, "up", 0)
	if n := tableCount(t, url); n != 17 {
		t.Fatalf("after second up: %d app tables, want 17", n)
	}
}

func tableCount(t *testing.T, url string) int {
	t.Helper()
	ctx := context.Background()
	conn, err := pgx.Connect(ctx, url)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close(ctx)
	var n int
	err = conn.QueryRow(ctx, `SELECT count(*) FROM information_schema.tables
		WHERE table_schema = 'public' AND table_type = 'BASE TABLE'
		AND table_name NOT IN ('spatial_ref_sys', 'goose_db_version')`).Scan(&n)
	if err != nil {
		t.Fatal(err)
	}
	return n
}

// onboarded_at appears only once name, gender and a verified phone all exist, and is never cleared.
func TestOnboardedTrigger(t *testing.T) {
	url := testdb.URL(t)
	testdb.Migrate(t, url, "up", 0)
	ctx := context.Background()
	conn, err := pgx.Connect(ctx, url)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close(ctx)
	id := "0190a000-0000-7000-8000-000000000001"
	exec := func(sql string) {
		t.Helper()
		if _, err := conn.Exec(ctx, sql, id); err != nil {
			t.Fatal(err)
		}
	}
	onboarded := func() bool {
		var ok bool
		if err := conn.QueryRow(ctx, `SELECT onboarded_at IS NOT NULL FROM users WHERE id = $1`, id).Scan(&ok); err != nil {
			t.Fatal(err)
		}
		return ok
	}
	exec(`INSERT INTO users (id, name, phone, phone_verified_at) VALUES ($1, '', '+919800000001', now())`)
	exec(`UPDATE users SET gender = 'female' WHERE id = $1`)
	if onboarded() {
		t.Fatal("onboarded without a name")
	}
	exec(`UPDATE users SET name = 'Asha' WHERE id = $1`)
	if !onboarded() {
		t.Fatal("not onboarded with name, gender, verified phone")
	}
	exec(`UPDATE users SET bio = 'hi' WHERE id = $1`)
	if !onboarded() {
		t.Fatal("onboarded_at cleared by a later update")
	}
}
