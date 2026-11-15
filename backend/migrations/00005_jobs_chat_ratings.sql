-- +goose Up
CREATE TABLE jobs (
  id         uuid PRIMARY KEY,
  kind       text NOT NULL,
  payload    jsonb NOT NULL DEFAULT '{}',
  run_at     timestamptz NOT NULL DEFAULT now(),
  attempts   int NOT NULL DEFAULT 0 CHECK (attempts >= 0),
  locked_at  timestamptz,
  done_at    timestamptz,
  last_error text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX jobs_due_idx ON jobs (run_at) WHERE done_at IS NULL;
CREATE TRIGGER jobs_updated_at BEFORE UPDATE ON jobs FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE conversations (
  id              uuid PRIMARY KEY,
  ride_id         uuid NOT NULL REFERENCES rides(id),
  passenger_id    uuid NOT NULL REFERENCES users(id),
  last_seq        bigint NOT NULL DEFAULT 0 CHECK (last_seq >= 0),
  last_message_at timestamptz,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  UNIQUE (ride_id, passenger_id)
);
CREATE INDEX conversations_passenger_last_msg_idx ON conversations (passenger_id, last_message_at);
CREATE TRIGGER conversations_updated_at BEFORE UPDATE ON conversations FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE messages (
  id              uuid PRIMARY KEY,
  conversation_id uuid NOT NULL REFERENCES conversations(id),
  seq             bigint NOT NULL CHECK (seq > 0),
  sender_id       uuid NOT NULL REFERENCES users(id),
  client_msg_id   text NOT NULL,
  body            text NOT NULL CHECK (char_length(body) BETWEEN 1 AND 2000),
  created_at      timestamptz NOT NULL DEFAULT now(),
  UNIQUE (conversation_id, seq),
  UNIQUE (conversation_id, sender_id, client_msg_id)
);

CREATE TABLE ratings (
  id          uuid PRIMARY KEY,
  booking_id  uuid NOT NULL REFERENCES bookings(id),
  rater_id    uuid NOT NULL REFERENCES users(id),
  ratee_id    uuid NOT NULL REFERENCES users(id),
  stars       int NOT NULL CHECK (stars BETWEEN 1 AND 5),
  comment     text,
  revealed_at timestamptz,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now(),
  UNIQUE (booking_id, rater_id),
  CHECK (rater_id <> ratee_id)
);
CREATE INDEX ratings_ratee_revealed_idx ON ratings (ratee_id, created_at DESC, id DESC) WHERE revealed_at IS NOT NULL;
CREATE TRIGGER ratings_updated_at BEFORE UPDATE ON ratings FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- +goose Down
DROP TABLE ratings;
DROP TABLE messages;
DROP TABLE conversations;
DROP TABLE jobs;
