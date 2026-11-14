# Sahyatri local dev. `make up` starts the database, the API and the app.
#   make up                     iOS simulator (default)
#   make up PLATFORM=android    Android emulator
#   make api | db | app         one piece at a time
#   make down                   stop the API and the database (data is kept)
#   make status | logs
export PLATFORM ?= ios
export API_PORT ?= 8081

.PHONY: up db api app down status logs
up db api app down status logs:
	@./scripts/dev.sh $@
