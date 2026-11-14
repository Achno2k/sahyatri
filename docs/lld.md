# Sahyatri LLD (phase 1)

Follows `docs/system-design.md`. Addresses round 1 of `docs/design-review.md`.

## Conventions
- IDs: UUID v7. Time: `timestamptz`, UTC in storage, India time for date filters.
- Money: integer paise plus `currency` ('INR'). No floats.
- Every mutable table has `created_at`, `updated_at`.
- Every column is NOT NULL unless marked NULL or listed here. All paise and count columns CHECK >= 0.
- NULL until the event happens: rides.cancelled_at, rides.completed_at, rides.note, bookings.approval_expires_at, bookings.paid_at, bookings.confirmed_at, bookings.closed_at, payment_attempts.captured_at, refunds.next_retry_at, refunds.last_error, jobs.locked_at, jobs.done_at, jobs.last_error, conversations.last_message_at, sessions.last_used_at, ride_stops.arrive_at.
- No cascading deletes on anything with booking or money history. Users and vehicles soft-delete (`deleted_at`).
- One API instance at launch. No Redis. Postgres holds OTPs, jobs and chat history.

## Repo layout
```
sahyatri/
  backend/                Go module
    cmd/api/              main: HTTP server + worker loop
    internal/
      platform/           config, db (pgx), httpx, auth middleware, jobs, logger
      auth/ users/ vehicles/ rides/ search/ bookings/ payments/ chat/ ratings/ notifications/
    migrations/           goose SQL files
  app/                    Flutter
  docs/
```
Each module: `routes.go` -> `handler.go` -> `service.go` (interface + impl) -> `repo.go` (interface + Postgres impl), plus `models.go`.

`platform/httpx`: decode JSON, validate, encode, one error envelope `{error:{code,message,fields}}`. Handlers never write to the response directly.

Libraries: chi (router), pgx + sqlc (typed queries), goose (migrations), golang-jwt, coder/websocket.

## Schema

### users
- id PK
- phone text NULL, UNIQUE, E.164
- phone_verified_at NULL
- name text NOT NULL
- gender enum(male, female, other) NULL until onboarding
- email, dob, bio, photo_key NULL
- onboarded_at NULL (set when name, gender and verified phone all exist)
- rating_avg numeric(2,1) NULL, rating_count int NOT NULL DEFAULT 0 (visible ratings only)
- deleted_at NULL

### auth_identities
- id PK, user_id FK
- provider enum(phone, google, apple), provider_uid text
- UNIQUE (provider, provider_uid)

### otp_challenges
- id PK, phone, purpose enum(login, link_phone)
- code_hash (HMAC with server key), attempts int, expires_at (5 min), consumed_at NULL
- Index (phone, created_at)

### sessions (replaces `devices`)
- id PK, user_id FK
- platform enum(ios, android), fcm_token NULL
- expires_at (60 days), last_used_at, revoked_at NULL

### refresh_tokens
- id PK, session_id FK, token_hash UNIQUE
- consumed_at NULL (set once, never updated), retry_used bool DEFAULT false
- Every issued token keeps its row until the session expires, so any old token maps back to its session.

### vehicles
- id PK, owner_id FK
- make, model, color, plate NOT NULL
- passenger_seats int CHECK 1..6 (excludes driver)
- deleted_at NULL

### rides
- id PK, driver_id FK, vehicle_id FK
- vehicle_make, vehicle_model, vehicle_color, vehicle_plate (snapshot at publish, so later vehicle edits or deletion never change a ride)
- origin_name, origin_point geography(Point,4326) NOT NULL
- dest_name, dest_point geography(Point,4326) NOT NULL
- depart_at NOT NULL, distance_m int, duration_s int, route_polyline text
- seats_total int CHECK > 0, seats_left int CHECK 0 <= seats_left <= seats_total
- price_paise int CHECK >= 0 (per seat, stored as entered, no cap in phase 1)
- fee_paise int (per seat, from distance tier at publish)
- booking_mode enum(instant, approval)
- status enum(scheduled, in_progress, completed, cancelled)
- note, cancelled_at, completed_at
- Indexes: GiST(origin_point), GiST(dest_point), (depart_at) WHERE status = 'scheduled', (driver_id, depart_at)

### ride_stops (display only, intermediate stopovers)
- id PK, ride_id FK, seq int, name, point geography, arrive_at
- UNIQUE (ride_id, seq)
- Not used by search or booking.

### bookings
- id PK, ride_id FK, passenger_id FK
- seats int CHECK > 0
- seat_price_paise (per seat snapshot), fee_total_paise (exact amount charged)
- status enum(awaiting_payment, pending_approval, confirmed, declined, expired, cancelled, completed)
- hold_expires_at (checkout, 10 min), approval_expires_at NULL
- cancelled_by enum(passenger, driver) NULL, cancel_reason NULL
- idempotency_key text, request_hash text
- paid_at, confirmed_at, closed_at NULL
- UNIQUE (passenger_id, idempotency_key)
- UNIQUE (ride_id, passenger_id) WHERE status IN (awaiting_payment, pending_approval, confirmed)
- Indexes: (hold_expires_at) WHERE status = 'awaiting_payment', (approval_expires_at) WHERE status = 'pending_approval', (passenger_id, created_at), (ride_id, status)

### payment_orders
- id PK, booking_id FK, payer_id FK
- amount_paise, currency, gateway_order_id NULL UNIQUE
- status enum(creating, created, paid, failed)
- UNIQUE (booking_id)
- Row is inserted as `creating` before calling Razorpay, with our order ID sent as the Razorpay `receipt`. A retry reuses the row. If the ID was lost in a crash, the server finds the order at Razorpay by receipt before creating another.

### payment_attempts
- id PK, order_id FK, gateway_payment_id UNIQUE
- amount_paise, status enum(authorized, captured, failed), captured_at
- Never overwritten. At most one captured attempt funds a booking. Extra captures get a refund.

### refunds
- id PK, payment_attempt_id FK, booking_id FK
- amount_paise CHECK > 0, reason enum(declined, driver_cancelled, expired, passenger_cancelled, late_capture, duplicate_capture)
- status enum(requested, submitted, succeeded, failed)
- gateway_refund_id NULL UNIQUE, retry_count, next_retry_at, last_error
- UNIQUE (payment_attempt_id)  (one refund per captured payment in phase 1)
- Index (next_retry_at) WHERE status IN (requested, failed)

### webhook_events
- id PK, provider, event_id UNIQUE, type, payload jsonb, received_at, processed_at NULL

### jobs
- id PK, kind, payload jsonb, run_at, attempts, locked_at, done_at, last_error
- Index (run_at) WHERE done_at IS NULL
- Worker claims with `FOR UPDATE SKIP LOCKED`, retries with backoff.

### conversations
- id PK, ride_id FK, passenger_id FK
- last_seq bigint DEFAULT 0, last_message_at
- UNIQUE (ride_id, passenger_id)
- Index (passenger_id, last_message_at)

### messages
- id PK, conversation_id FK, seq bigint, sender_id FK
- client_msg_id text, body text CHECK length 1..2000, created_at
- UNIQUE (conversation_id, seq), UNIQUE (conversation_id, sender_id, client_msg_id)

### ratings
- id PK, booking_id FK, rater_id FK, ratee_id FK
- stars int CHECK 1..5, comment NULL, revealed_at NULL
- UNIQUE (booking_id, rater_id), CHECK rater_id <> ratee_id

## Booking rules

### Deadlines
- Checkout hold: 10 min from request, cut short at departure (instant) or at 5 h before departure (approval). Seats are reserved for that time.
- A capture is applied only if the ride is still scheduled and the hold has not passed, checked under the ride lock. Otherwise the booking expires and the capture is refunded.
- Approval deadline: 12 h after payment, or 5 h before departure, whichever is earlier.
- Approval-mode requests are rejected inside 5 h of departure. Instant bookings are allowed until departure.
- Max 2 unpaid holds per user at a time.

### Transitions
Every transition runs in one transaction: lock ride row, lock booking row, recheck status and deadline, change status, adjust `seats_left`, insert refund row and jobs if needed.

| From | Event | To | Seats | Money |
|---|---|---|---|---|
| (none) | passenger requests | awaiting_payment | hold | order created |
| awaiting_payment | capture verified, instant ride | confirmed | keep | none |
| awaiting_payment | capture verified, approval ride | pending_approval | keep | none |
| awaiting_payment | hold passes | expired | release | none |
| awaiting_payment | passenger cancels | cancelled | release | none (late capture refunded) |
| awaiting_payment | owner cancels ride | cancelled | release | none (late capture refunded) |
| pending_approval | owner accepts | confirmed | keep | none |
| pending_approval | owner declines | declined | release | full refund |
| pending_approval | deadline passes | expired | release | full refund |
| pending_approval or confirmed | passenger cancels, 5 h or more before departure | cancelled | release | full refund |
| confirmed | passenger cancels, under 5 h before departure | cancelled | release | 50% refund |
| pending_approval or confirmed | owner cancels ride | cancelled | release | full refund |
| confirmed | ride completes | completed | none | none |
| expired, declined, cancelled | late capture arrives | unchanged | none | full refund |

- Invariant on scheduled rides: held + confirmed + `seats_left` = `seats_total`. Tested on every transition.
- Owner cancelling a ride closes every booking in awaiting_payment, pending_approval and confirmed in the same transaction.
- Reusing an idempotency key with a different `request_hash` returns 409.
- Terminal bookings never revive.
- Cancellation is all-or-nothing for a multi-seat booking.
- Driver cannot book own ride.

### Ride edits and completion
- Once a ride has any booking in awaiting_payment, pending_approval or confirmed: price, time, route, vehicle, seats and booking mode are locked. Owner can only cancel.
- Note text stays editable.
- Publish and edit lock the vehicle row and check: owner is the driver, vehicle not deleted, `seats_total <= passenger_seats`.
- A job marks the ride and its confirmed bookings completed at `depart_at + duration_s + 1 h`. Under the ride lock it checks the ride is still scheduled or in_progress and that the current due time has passed. If not due it reschedules itself, if cancelled it does nothing. Running twice changes nothing.

## Payments (Razorpay)
- Server creates the order from `fee_total_paise`. Client never sends an amount.
- Client success callback posts the signature. Server verifies it against the stored order ID, then confirms with the payment fetch API. Client success alone proves nothing.
- Webhook: verify signature over raw body, insert `webhook_events` (unique event ID) before acknowledging, then process.
- Processing checks order, amount, currency and payer against our rows. Status never moves backward (captured stays captured).
- Refunds: row inserted in the booking transaction. Worker submits it. On an unclear result it fetches refund state from Razorpay before retrying.
- Reconcile job every 15 min: orders stuck in `created`, refunds stuck in `submitted`, captures on terminal bookings.
- Fee tiers by `distance_m`: under 100 km Rs 9, 100 to 300 km Rs 19, over 300 km Rs 29, per seat.

## Auth
- OTP: 6 digits, 5 min expiry, 5 attempts, 30 s resend cooldown, 5 sends per phone per hour, 20 per IP per hour. Verify and consume in one UPDATE. Dev mode uses a fixed code.
- Google/Apple: server verifies the ID token (issuer, audience, expiry, nonce). Never auto-link by email.
- Linking a phone that already belongs to another user fails with a clear error. No merge flow in phase 1.
- Access JWT: HS256, 15 min, claims sub, sid, iss, aud, exp.
- Refresh: lock the session row, mark the presented token consumed, issue a new one.
- A consumed token is accepted one more time if `consumed_at` is under 60 s old and `retry_used` is false. That sets `retry_used` and issues a fresh token (covers a lost response). Any other use of a consumed token revokes the session.
- The app sends one refresh at a time.
- Logout revokes the session. Logout-all revokes all sessions for the user. Access tokens stay valid up to 15 min after logout.
- WebSocket: authenticates with the access token on connect. Server closes it at token expiry and the client reconnects.

## Authorization
- Acting user always comes from the session, never from the request body.
- Accept, decline, cancel ride, edit ride: ride driver only.
- Pay, cancel booking: booking passenger only.
- Booking detail: its passenger or the ride driver. `GET /rides/{id}/bookings`: ride driver only.
- Vehicle read, create, edit, delete: owner only.
- `PATCH /me` accepts only name, gender, email, dob, bio. Phone, verification, onboarding state and rating fields are set by the server only.
- Conversation read, send, subscribe: the ride driver or that conversation's passenger.
- Payment and refund detail: payer only.
- Public profile type omits phone, dob, email, sessions.
- Request, publish and chat need `onboarded_at`.
- Photo upload: presigned S3 PUT to a key under the caller's user ID, 5 MB, JPEG/PNG/WebP.

## Search
- Input: from point, to point, India-time date, seats.
- `ST_DWithin(origin_point, from, 15 km) AND ST_DWithin(dest_point, to, 15 km)`.
- Filters: status scheduled, `depart_at` inside that India day and in the future, `seats_left >= seats`.
- Order by `depart_at, id`. Keyset pagination on the same pair.

## Chat
- Send: lock conversation row, `seq = last_seq + 1`, insert message, update `last_seq` and `last_message_at`, commit, then push to connected sockets and FCM.
- A repeat `client_msg_id` returns the stored message.
- Reconnect: client asks for messages with `seq > last seen`.
- Live fan-out uses an in-process connection registry (one instance).
- Limits: 2000 chars, 20 messages per minute per user, 10 new conversations per day per user.

## Ratings
- Allowed: passenger and driver of a completed booking, once each, within 7 days of `completed_at`. No edits.
- Reveal: when both have rated, or by a job at `completed_at + 7 d`.
- Submit locks the booking row, inserts the rating, then checks whether both exist. This stops two simultaneous ratings from missing each other.
- Reveal sets `revealed_at` and recomputes each ratee's `rating_avg` and `rating_count` from revealed ratings only, in the same transaction, locking the user rows in ID order.
- Unrevealed ratings never appear in any response.

## Jobs
| Kind | Trigger |
|---|---|
| expire_checkout | booking `hold_expires_at` |
| expire_approval | booking `approval_expires_at` |
| submit_refund | refund row inserted |
| reconcile_payments | every 15 min |
| complete_ride | `depart_at + duration_s + 1 h` |
| reveal_ratings | `completed_at + 7 d` |
| send_push | after booking, chat and rating events |

Handlers also check deadlines themselves, so a late worker cannot cause a wrong accept.

## API (v1, JSON, all under /v1)
- Auth: `POST /auth/otp/send`, `POST /auth/otp/verify`, `POST /auth/google`, `POST /auth/apple`, `POST /auth/refresh`, `POST /auth/logout`, `POST /auth/logout-all`
- Users: `GET /me`, `PATCH /me`, `POST /me/phone/send`, `POST /me/phone/verify`, `POST /me/photo-url`, `PUT /me/fcm-token`, `GET /users/{id}`, `GET /users/{id}/ratings`
- Vehicles: `GET /vehicles`, `POST /vehicles`, `PATCH /vehicles/{id}`, `DELETE /vehicles/{id}`
- Rides: `POST /rides`, `GET /rides/{id}`, `PATCH /rides/{id}`, `POST /rides/{id}/cancel`, `GET /me/rides?tab=upcoming|past|cancelled`, `GET /rides/{id}/bookings`
- Search: `GET /search/rides`
- Bookings: `POST /rides/{id}/bookings` (Idempotency-Key header), `GET /bookings/{id}`, `GET /me/bookings`, `POST /bookings/{id}/accept`, `POST /bookings/{id}/decline`, `POST /bookings/{id}/cancel`
- Payments: `POST /bookings/{id}/payment/verify`, `POST /webhooks/razorpay`
- Chat: `POST /rides/{id}/conversation`, `GET /conversations`, `GET /conversations/{id}/messages?after_seq=`, `POST /conversations/{id}/messages`, `GET /ws`
- Ratings: `POST /bookings/{id}/rating`
- Places: `GET /places/autocomplete`, `GET /places/route` (server proxies Google so the key stays off the device)

## Before live payments (not before coding)
- Managed Postgres with automated backups and one tested restore.
- Alerts: refunds older than 1 h, unmatched captures, stale holds, failed jobs.
- Secrets outside the repo and logs. Request ID on every log line.
- Legal opinion on cost-sharing rules per state.
