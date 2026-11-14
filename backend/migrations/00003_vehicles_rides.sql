-- +goose Up
CREATE TYPE booking_mode AS ENUM ('instant', 'approval');
CREATE TYPE ride_status AS ENUM ('scheduled', 'in_progress', 'completed', 'cancelled');

CREATE TABLE vehicles (
  id              uuid PRIMARY KEY,
  owner_id        uuid NOT NULL REFERENCES users(id),
  make            text NOT NULL,
  model           text NOT NULL,
  color           text NOT NULL,
  plate           text NOT NULL,
  passenger_seats int NOT NULL CHECK (passenger_seats BETWEEN 1 AND 6),
  deleted_at      timestamptz,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX vehicles_owner_idx ON vehicles (owner_id, created_at) WHERE deleted_at IS NULL;
CREATE TRIGGER vehicles_updated_at BEFORE UPDATE ON vehicles FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE rides (
  id             uuid PRIMARY KEY,
  driver_id      uuid NOT NULL REFERENCES users(id),
  vehicle_id     uuid NOT NULL REFERENCES vehicles(id),
  vehicle_make   text NOT NULL,
  vehicle_model  text NOT NULL,
  vehicle_color  text NOT NULL,
  vehicle_plate  text NOT NULL,
  origin_name    text NOT NULL,
  origin_point   geography(Point, 4326) NOT NULL,
  dest_name      text NOT NULL,
  dest_point     geography(Point, 4326) NOT NULL,
  depart_at      timestamptz NOT NULL,
  distance_m     int NOT NULL CHECK (distance_m >= 0),
  duration_s     int NOT NULL CHECK (duration_s >= 0),
  route_polyline text NOT NULL,
  seats_total    int NOT NULL CHECK (seats_total > 0),
  seats_left     int NOT NULL CHECK (seats_left >= 0 AND seats_left <= seats_total),
  price_paise    int NOT NULL CHECK (price_paise >= 0),
  fee_paise      int NOT NULL CHECK (fee_paise >= 0),
  currency       text NOT NULL DEFAULT 'INR' CHECK (currency = 'INR'),
  booking_mode   booking_mode NOT NULL,
  status         ride_status NOT NULL DEFAULT 'scheduled',
  note           text,
  cancelled_at   timestamptz,
  completed_at   timestamptz,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX rides_origin_point_idx ON rides USING gist (origin_point);
CREATE INDEX rides_dest_point_idx ON rides USING gist (dest_point);
CREATE INDEX rides_scheduled_depart_idx ON rides (depart_at) WHERE status = 'scheduled';
CREATE INDEX rides_driver_depart_idx ON rides (driver_id, depart_at);
CREATE TRIGGER rides_updated_at BEFORE UPDATE ON rides FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE ride_stops (
  id         uuid PRIMARY KEY,
  ride_id    uuid NOT NULL REFERENCES rides(id),
  seq        int NOT NULL CHECK (seq >= 0),
  name       text NOT NULL,
  point      geography(Point, 4326) NOT NULL,
  arrive_at  timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (ride_id, seq)
);
CREATE TRIGGER ride_stops_updated_at BEFORE UPDATE ON ride_stops FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- +goose Down
DROP TABLE ride_stops;
DROP TABLE rides;
DROP TABLE vehicles;
DROP TYPE ride_status;
DROP TYPE booking_mode;
