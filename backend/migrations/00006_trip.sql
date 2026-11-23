-- +goose Up
-- Phase 2a: exact pickup/drop points and chosen route on rides, fee-off bookings without a hold,
-- stored route options, and live trip locations.
ALTER TABLE rides
  ADD COLUMN pickup_name     text,
  ADD COLUMN pickup_address  text,
  ADD COLUMN pickup_point    geography(Point, 4326),
  ADD COLUMN pickup_note     text,
  ADD COLUMN drop_name       text,
  ADD COLUMN drop_address    text,
  ADD COLUMN drop_point      geography(Point, 4326),
  ADD COLUMN drop_note       text,
  ADD COLUMN route_summary   text,
  ADD COLUMN route_has_tolls boolean,
  ADD COLUMN heading_at      timestamptz,
  ADD COLUMN started_at      timestamptz;

-- Fee off: no checkout hold. A booking awaiting payment still needs one.
ALTER TABLE bookings ALTER COLUMN hold_expires_at DROP NOT NULL;
ALTER TABLE bookings ADD CONSTRAINT bookings_hold_when_awaiting_payment
  CHECK (hold_expires_at IS NOT NULL OR status <> 'awaiting_payment');

-- Route options from POST /places/route, kept 2 h; POST /rides copies the chosen one by id.
CREATE TABLE route_quotes (
  id          uuid PRIMARY KEY,
  user_id     uuid NOT NULL REFERENCES users(id),
  from_point  geography(Point, 4326) NOT NULL,
  to_point    geography(Point, 4326) NOT NULL,
  distance_m  int NOT NULL CHECK (distance_m >= 0),
  duration_s  int NOT NULL CHECK (duration_s >= 0),
  polyline    text NOT NULL,
  summary     text NOT NULL,
  has_tolls   boolean,
  expires_at  timestamptz NOT NULL,
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX route_quotes_expires_idx ON route_quotes (expires_at);

-- Driver's latest point per ride.
CREATE TABLE ride_live (
  ride_id     uuid PRIMARY KEY REFERENCES rides(id),
  point       geography(Point, 4326) NOT NULL,
  accuracy_m  real,
  speed_mps   real,
  heading_deg real,
  recorded_at timestamptz NOT NULL,
  updated_at  timestamptz NOT NULL DEFAULT now()
);
CREATE TRIGGER ride_live_updated_at BEFORE UPDATE ON ride_live FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- Thinned driver trail (about one point per 30 s), purged 24 h after the ride ends.
CREATE TABLE ride_trail (
  id          bigserial PRIMARY KEY,
  ride_id     uuid NOT NULL REFERENCES rides(id),
  point       geography(Point, 4326) NOT NULL,
  recorded_at timestamptz NOT NULL,
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ride_trail_ride_recorded_idx ON ride_trail (ride_id, recorded_at);

-- Passenger's latest point while the driver is heading to the pickup.
CREATE TABLE booking_live (
  booking_id  uuid PRIMARY KEY REFERENCES bookings(id),
  point       geography(Point, 4326) NOT NULL,
  accuracy_m  real,
  speed_mps   real,
  heading_deg real,
  recorded_at timestamptz NOT NULL,
  updated_at  timestamptz NOT NULL DEFAULT now()
);
CREATE TRIGGER booking_live_updated_at BEFORE UPDATE ON booking_live FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- +goose Down
DROP TABLE booking_live;
DROP TABLE ride_trail;
DROP TABLE ride_live;
DROP TABLE route_quotes;
-- Fee-off bookings have no hold; give them one in the past so NOT NULL can come back.
UPDATE bookings SET hold_expires_at = created_at WHERE hold_expires_at IS NULL;
ALTER TABLE bookings DROP CONSTRAINT bookings_hold_when_awaiting_payment;
ALTER TABLE bookings ALTER COLUMN hold_expires_at SET NOT NULL;
ALTER TABLE rides
  DROP COLUMN pickup_name,
  DROP COLUMN pickup_address,
  DROP COLUMN pickup_point,
  DROP COLUMN pickup_note,
  DROP COLUMN drop_name,
  DROP COLUMN drop_address,
  DROP COLUMN drop_point,
  DROP COLUMN drop_note,
  DROP COLUMN route_summary,
  DROP COLUMN route_has_tolls,
  DROP COLUMN heading_at,
  DROP COLUMN started_at;
