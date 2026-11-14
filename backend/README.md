# Sahyatri backend

Go modular monolith: HTTP API (`/v1`) and the jobs worker in one process (`cmd/api`).
Design: `../docs/system-design.md`, `../docs/lld.md`. API contract: `../docs/api/openapi.yaml`.

## Run locally
```sh
cp .env.example .env        # fill JWT_SECRET and OTP_HMAC_KEY (openssl rand -hex 32)
make db-up                  # PostGIS on localhost:54329 (creates sahyatri and sahyatri_test)
make migrate-up
make run                    # http://localhost:8081, health at /healthz
```
With `OTP_DEV_MODE=true` every OTP is `123456`.

## Tests
`make test`. Integration tests (migrations, jobs, auth flows) need `TEST_DATABASE_URL`; each test
package creates and drops its own database, so the URL's user needs CREATEDB. Without it they skip.

## Layout
- `internal/platform`: config, db (pgx pool, `dbq` = sqlc output), httpx (all request/response/error I/O),
  authn (JWT + auth/onboarding middleware), jobs (Postgres queue), logger, testdb.
- `internal/<module>`: `routes.go` -> `handler.go` -> `service.go` -> `repo.go`, plus `models.go`.
- `queries/<module>.sql`: sqlc queries; run `make sqlc` after editing them or the migrations.
- `migrations/`: goose SQL.
