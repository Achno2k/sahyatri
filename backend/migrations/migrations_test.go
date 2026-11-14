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
