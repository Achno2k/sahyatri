# Phase 2a: booking without a fee, pickup points, route choice, live trip

Binding brief for this round. `docs/lld.md` still holds for everything not changed here.
UI reference: `docs/design/` (updated 19 Nov): `Publish`, `Detail`, `Confirmed`, `PickupPin`, `Pickup`, `Live`, `Arrived`, `Offer`.
The prototype is a reference for look and flow, not a spec: where it disagrees with this file, this file wins.

## Owner decisions (19 Nov)
1. The booking fee stays in the code behind a switch, off at launch.
2. Passengers pay the car owner directly. The app takes no money. The owner is still deciding the payment flow, so there is no pay step this round.
3. No Govt ID or selfie verification this round.
4. The owner picks an origin place, then picks a pickup point from a list of spots near it. Same for the drop.
5. No stopovers.
6. Background location for the car owner. Passengers share location only while the pickup screen is open.
7. The car owner starts and ends the trip.

## Scope

### A. Fee switch
- Config `BOOKING_FEE_ENABLED`, default `false`.
- Off: `POST /rides/{id}/bookings` creates the booking in `pending_approval` (approval mode) or `confirmed` (instant). No payment order, no checkout hold, no refunds on any transition. `fee_paise` is 0 on new rides and bookings.
- On: today's behaviour, unchanged, and its tests keep passing.
- The app reads the switch from the API (a field on the ride or a config endpoint, backend lead decides) and hides checkout, fee lines and refund copy when off.
- Rules that stay with the fee off: approval deadline (12 h after request or 5 h before departure, whichever is earlier), approval requests refused inside 5 h of departure, one live booking per passenger per ride, ride locked once it has a live booking, cancel rules without the money part.

### B. Pickup and drop points
- New `GET /places/nearby` : given a point, returns meeting spots near it (petrol pumps, metro and railway stations, bus stands), nearest first, each with name, short address, point and distance. Real provider: Google Places (New) Nearby Search. `PLACES_DEV_MODE` returns deterministic fixtures for any point.
- A ride stores the area (public name and point, as today's origin and destination) plus an exact pickup point and drop point (name, address, point, optional owner note).
- Privacy: search results and ride detail show only the area name. The exact pickup and drop points are returned only to the driver and to passengers whose booking is `confirmed` or `completed`. Enforced on the server, with tests.
- Search keeps matching on the area points for now.

### C. Route choice
- `POST /places/route` returns up to three alternatives: distance, duration, a short "via" summary, toll flag if the provider gives one, and the encoded line. Real provider: Google Routes API with alternatives. Dev mode returns three deterministic variants.
- The owner picks one at publish. The server must not trust a client-supplied line, distance or duration: the backend lead picks the mechanism (signed route token or server-side recompute).
- Ride detail returns the chosen line so the app can draw it.

### D. Trip lifecycle (owner drives it)
- `POST /rides/{id}/heading` : owner is on the way to the pickup. Allowed from 30 min before departure. Turns tracking on. Confirmed passengers get a push and a WebSocket event.
- `POST /rides/{id}/start` : ride goes `in_progress`. Needs at least one confirmed booking. Pending requests on that ride are closed as today's rules say for departure.
- `POST /rides/{id}/end` : ride and its confirmed bookings go `completed`; ratings open. The existing auto-complete job stays as the fallback.
- Passenger quick signals from the pickup screen: "I'm here" and "Running late". They reach the owner as a chat message in the booking's conversation plus a push.
- No per-passenger boarding step, no no-show handling this round.

### E. Live location
- Owner: `POST /rides/{id}/location` with a small batch of points (lat, lng, accuracy, speed, heading, recorded_at). Plain REST so it works from a background task. Accepted only from the driver, only between `heading` and `end`.
- Server keeps the latest point per ride and a thinned trail (about one point per 30 s). Trail rows are deleted 24 h after the ride ends, by a job.
- Fan-out: `{type:"ride_location", ride_id, point, eta_s}` over the existing WebSocket to the driver's and confirmed passengers' sockets.
- `GET /rides/{id}/live` : snapshot for a fresh screen (ride status, phase, latest point, ETA, route line, pickup and drop points). Driver and confirmed passengers only.
- Passenger to owner: `POST /bookings/{id}/location`, accepted only between `heading` and `start`, kept as latest point only, shown to the driver.
- ETA can be simple this round: remaining distance along the route at the route's average speed.
- Rate limit location posts per ride. Reject points with impossible coordinates or timestamps far in the future.

### F. App screens
- Publish: origin place, pickup point list, destination place, drop point list, route choice on a map, then date, time, seats, price, booking mode, note, review. Single date. A "ride is live" page after publish.
- Ride detail: map with the route and area markers; fee lines hidden when the switch is off; "exact spot unlocks after your seat is confirmed".
- Confirmed booking: exact pickup spot, "Open in Maps", "Track owner" once the owner is heading, cancel.
- Pickup screen (passenger): map with the owner's car and own position, distance and ETA, "I'm here" and "Running late", chat shortcut.
- Live trip screen (passenger): map with route and car, arrival time, then Arrived, then the existing rating screen.
- Owner trip screen: "Heading to pickup", "Start trip", "End trip", map with passengers' positions before start, list of confirmed passengers.
- Maps: Google Maps SDK through `google_maps_flutter`. Keys come from build config, never the repo. Without a key the app must not crash: map areas show a placeholder and everything else works.
- Owner background location: runs from `heading` to `end` with the screen off. iOS "Always" permission with clear purpose strings; Android foreground service with a persistent notification. Stops by itself when the ride ends or the owner signs out.

## Out of scope
Stopovers, ride rules, pay-by-UPI step, Govt ID and selfie checks, SOS, off-route alerts, family share link, masked calls, no-show and rescue seats, night-ride rules, booking for someone else, milestones, sort and ride alerts in search, email login, share link, dark theme, editing date and time after bookings exist.

## Keys and dev mode
- No Google key exists yet; the owner is creating one. Everything must work end to end with `PLACES_DEV_MODE=true`.
- Server key: env `GOOGLE_MAPS_API_KEY` (Places API (New), Routes API). App keys: Android and iOS Maps SDK keys through build config. Only `.env.example` and placeholders in the repo.

## Standing rules
- Backend layering: `routes -> handler -> service (interface) -> repo (interface)`, shared `internal/platform/httpx`, error envelope unchanged. sqlc + goose; new migration files only, never edit an applied one.
- `docs/api/openapi.yaml` is the contract and is owned by the backend lead. Any change to it is reported up.
- Commits as the repo's configured git user. No secrets. Nothing is pushed.
- Agents never get `--permission-mode`.
