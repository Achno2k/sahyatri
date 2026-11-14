-include .env
export

GOOSE = go run github.com/pressly/goose/v3/cmd/goose@v3.26.0 -dir migrations postgres "$(DATABASE_URL)"
SQLC  = go run github.com/sqlc-dev/sqlc/cmd/sqlc@v1.29.0

.PHONY: run test db-up db-down migrate-up migrate-down sqlc

run:
	go run ./cmd/api

# Integration tests run when TEST_DATABASE_URL is set (see .env.example), otherwise they skip.
test:
	go test ./...

db-up:
	docker compose up -d

db-down:
	docker compose stop

migrate-up:
	$(GOOSE) up

# Rolls back the latest migration.
migrate-down:
	$(GOOSE) down

sqlc:
	$(SQLC) generate
