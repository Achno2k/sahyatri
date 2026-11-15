-- +goose Up
CREATE TYPE booking_status AS ENUM ('awaiting_payment', 'pending_approval', 'confirmed', 'declined', 'expired', 'cancelled', 'completed');
CREATE TYPE booking_actor AS ENUM ('passenger', 'driver');
CREATE TYPE payment_order_status AS ENUM ('creating', 'created', 'paid', 'failed');
CREATE TYPE payment_attempt_status AS ENUM ('authorized', 'captured', 'failed');
CREATE TYPE refund_reason AS ENUM ('declined', 'driver_cancelled', 'expired', 'passenger_cancelled', 'late_capture', 'duplicate_capture');
CREATE TYPE refund_status AS ENUM ('requested', 'submitted', 'succeeded', 'failed');

CREATE TABLE bookings (
  id                  uuid PRIMARY KEY,
  ride_id             uuid NOT NULL REFERENCES rides(id),
  passenger_id        uuid NOT NULL REFERENCES users(id),
  seats               int NOT NULL CHECK (seats > 0),
  seat_price_paise    int NOT NULL CHECK (seat_price_paise >= 0),
  fee_total_paise     int NOT NULL CHECK (fee_total_paise >= 0),
  currency            text NOT NULL DEFAULT 'INR' CHECK (currency = 'INR'),
  status              booking_status NOT NULL,
  hold_expires_at     timestamptz NOT NULL,
  approval_expires_at timestamptz,
  cancelled_by        booking_actor,
  cancel_reason       text,
  idempotency_key     text NOT NULL,
  request_hash        text NOT NULL,
  paid_at             timestamptz,
  confirmed_at        timestamptz,
  closed_at           timestamptz,
  created_at          timestamptz NOT NULL DEFAULT now(),
  updated_at          timestamptz NOT NULL DEFAULT now(),
  UNIQUE (passenger_id, idempotency_key)
);
CREATE UNIQUE INDEX bookings_live_ride_passenger_uq ON bookings (ride_id, passenger_id)
  WHERE status IN ('awaiting_payment', 'pending_approval', 'confirmed');
CREATE INDEX bookings_hold_expires_idx ON bookings (hold_expires_at) WHERE status = 'awaiting_payment';
CREATE INDEX bookings_approval_expires_idx ON bookings (approval_expires_at) WHERE status = 'pending_approval';
CREATE INDEX bookings_passenger_created_idx ON bookings (passenger_id, created_at);
CREATE INDEX bookings_ride_status_idx ON bookings (ride_id, status);
CREATE TRIGGER bookings_updated_at BEFORE UPDATE ON bookings FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE payment_orders (
  id               uuid PRIMARY KEY,
  booking_id       uuid NOT NULL UNIQUE REFERENCES bookings(id),
  payer_id         uuid NOT NULL REFERENCES users(id),
  amount_paise     int NOT NULL CHECK (amount_paise >= 0),
  currency         text NOT NULL DEFAULT 'INR' CHECK (currency = 'INR'),
  gateway_order_id text UNIQUE,
  status           payment_order_status NOT NULL DEFAULT 'creating',
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now()
);
CREATE TRIGGER payment_orders_updated_at BEFORE UPDATE ON payment_orders FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE payment_attempts (
  id                 uuid PRIMARY KEY,
  order_id           uuid NOT NULL REFERENCES payment_orders(id),
  gateway_payment_id text NOT NULL UNIQUE,
  amount_paise       int NOT NULL CHECK (amount_paise >= 0),
  currency           text NOT NULL DEFAULT 'INR' CHECK (currency = 'INR'),
  status             payment_attempt_status NOT NULL,
  captured_at        timestamptz,
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX payment_attempts_order_idx ON payment_attempts (order_id);
CREATE TRIGGER payment_attempts_updated_at BEFORE UPDATE ON payment_attempts FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE refunds (
  id                 uuid PRIMARY KEY,
  payment_attempt_id uuid NOT NULL UNIQUE REFERENCES payment_attempts(id),
  booking_id         uuid NOT NULL REFERENCES bookings(id),
  amount_paise       int NOT NULL CHECK (amount_paise > 0),
  currency           text NOT NULL DEFAULT 'INR' CHECK (currency = 'INR'),
  reason             refund_reason NOT NULL,
  status             refund_status NOT NULL DEFAULT 'requested',
  gateway_refund_id  text UNIQUE,
  retry_count        int NOT NULL DEFAULT 0 CHECK (retry_count >= 0),
  next_retry_at      timestamptz,
  last_error         text,
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX refunds_next_retry_idx ON refunds (next_retry_at) WHERE status IN ('requested', 'failed');
CREATE INDEX refunds_booking_idx ON refunds (booking_id);
CREATE TRIGGER refunds_updated_at BEFORE UPDATE ON refunds FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE webhook_events (
  id           uuid PRIMARY KEY,
  provider     text NOT NULL,
  event_id     text NOT NULL UNIQUE,
  type         text NOT NULL,
  payload      jsonb NOT NULL,
  received_at  timestamptz NOT NULL DEFAULT now(),
  processed_at timestamptz,
  created_at   timestamptz NOT NULL DEFAULT now(),
  updated_at   timestamptz NOT NULL DEFAULT now()
);
CREATE TRIGGER webhook_events_updated_at BEFORE UPDATE ON webhook_events FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- +goose Down
DROP TABLE webhook_events;
DROP TABLE refunds;
DROP TABLE payment_attempts;
DROP TABLE payment_orders;
DROP TABLE bookings;
DROP TYPE refund_status;
DROP TYPE refund_reason;
DROP TYPE payment_attempt_status;
DROP TYPE payment_order_status;
DROP TYPE booking_actor;
DROP TYPE booking_status;
