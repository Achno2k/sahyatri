# Sahyatri system design (phase 1 draft)

Diagram: `docs/sahyatri-design.png` (source `docs/sahyatri-design.excalidraw`).

## Product
- Intercity scheduled carpool for India. Competes with BlaBlaCar on trust.
- One account, two roles: passenger and car owner.
- Solo developer. Built in phases.

## Phase 1 scope
- In: auth, profile, vehicles, publish ride, search, ride detail, request/accept, booking fee payment, your rides, chat, ratings.
- Out (later phases): ID verification (Parichay), live selfie, women-only rides, live tracking, SOS, no-show rescue, masked calls, admin panel, Hindi, end-to-end encrypted chat.
- Verified badges hidden until verification ships.

## Stack
- Mobile: Flutter (iOS + Android).
- Backend: Go, one modular monolith. REST plus WebSocket (chat).
- Data: Postgres + PostGIS, S3 (photos). No Redis at launch: one API instance, OTPs and jobs live in Postgres.
- External: SMS OTP provider, Google and Apple sign-in, Razorpay (fee and refunds), FCM, Google Maps.
- Hosting: AWS Mumbai (not final, cost matters).

## Backend conventions
- Layers: routes -> handler -> service interface -> repository.
- One shared HTTP package decodes and validates requests, encodes responses, and maps errors to one envelope.
- Modules: auth, users, vehicles, rides, search, bookings, payments, chat, ratings, notifications.

## Auth
- Phone OTP, Google, Apple. `auth_identities` links several providers to one user.
- Name, phone, gender required. Google/Apple sign-ups add phone (with OTP) before first request or publish.
- Access token: JWT, 15 min, not stored server side. Client keeps it in Keychain/Keystore.
- Refresh token: opaque random string, stored only as a SHA-256 hash in `sessions`, rotated on every use, one per device.

## Booking and money
- Ride has `booking_mode`: instant or approval.
- Passenger pays the platform booking fee in-app when sending the request.
- Seat price is paid by the passenger to the owner directly after the ride (outside the app).
- Seats are held for 10 min during checkout, then until the owner decides.
- Approval deadline: 12 h after payment or 5 h before departure, whichever is earlier.
- Full refund: owner declines, owner cancels, request times out, passenger cancels 5 h or more before departure.
- 50% refund: passenger cancels under 5 h before departure.
- Rides with live bookings are locked. Owner can only cancel.
- `seats_left` changes inside a row-locked transaction.
- Full-route pricing only. No partial-route bookings.
- Seat price is stored as entered. No fair-share cap in phase 1.

## Search
- PostGIS: match from/to against the ride's origin and destination only, within a radius. Filter by date and seats left.

## Chat
- Passenger can message the owner before booking.
- One conversation per (ride, passenger). WebSocket in the API, messages stored in Postgres.

## Ratings
- Double-blind: revealed when both have rated or 7 days after completion.

## Tables
Full schema, state transitions and API list: `docs/lld.md`.
