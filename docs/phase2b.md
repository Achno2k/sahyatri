# Phase 2b: store readiness, search and ride management, trust signals

Binding brief for this round. `docs/lld.md` and `docs/phase2-trip.md` still hold for everything not changed here.
UI reference: `docs/design/` (updated 23 Nov): `Verify`, `Privacy`, `Delete`, `DeleteWeb`, `Inbox`, `Confirmed`, `Publish`, `Find`, `Results`, `Detail`, `Offer`, `MyRides`, `Requests`, `Rate`, `Ratings`, `Profile`, `Safety`.
The prototype is a reference for look and flow, not a spec: where it disagrees with this file, this file wins.
Nothing here needs a payment provider, an ID vendor, email, WhatsApp or a domain.

## Rules assumed until the owner says otherwise (keep each as a config value)
- `LATE_CANCEL_HOURS=5`: a cancel inside this window before departure counts against reliability.
- `RIDE_EDIT_CUTOFF_HOURS=9`: a ride with live bookings can have its date and time changed until this many hours before departure.

## Bundle 1: store readiness

### Consent at sign-up
- Required: one checkbox "I agree to the Terms and Privacy Policy. I'm 18 or older." Optional: "Send me offers by SMS and email".
- Stored on the user: when accepted, which version, and the marketing choice. The server refuses to finish onboarding without acceptance.
- Existing users who never accepted are asked once on next open, before anything else.

### Location explanation
- A sheet explaining why location is collected ("live trip, pickup, only during an active trip, never for ads") shown before the phone's own permission prompt, for the owner (before heading) and the passenger (pickup screen). "Not now" must leave the app usable.

### Data and privacy screen (Profile → Data and privacy)
- What you've allowed: location, notifications, marketing (marketing is a toggle saved on the server).
- What we keep, why and for how long: static table from the prototype.
- Blocked members with Unblock.
- Download my data: the server returns the user's data as JSON (profile, vehicles, rides, bookings, ratings given and received, messages sent, reports made); the app saves or shares the file.
- Privacy policy and terms: the prototype's draft text, shown in the app, with the bracketed placeholders left visible.
- Close my account.

### Close account (in the app)
- Steps: what is deleted and what is kept, list of upcoming trips that will be cancelled, optional reason, a confirm checkbox, then an OTP to the account's phone.
- Refused while the user has a ride or booking in progress.
- On close: sessions revoked; upcoming rides the user drives are cancelled and their passengers told; the user's bookings are cancelled and owners told; the user disappears from search, profiles and new chats.
- Logging in within 14 days restores the account (cancelled trips stay cancelled).
- After 30 days a job erases personal data: name, phone, email, photo, bio, sign-in identities, push tokens, trusted contacts, message bodies, location points. Ride, booking, payment and report rows stay, pointing at an anonymised user.
- These cancels never count against anyone's reliability.

### Delete account on the web
- A plain public HTML page served by the API (`/delete-account`): enter phone, OTP, confirm. Same effect and same rate limits as the in-app flow. It must not reveal whether a phone number has an account.

### Report and block
- Report a member from a chat or from a past ride: reason from a fixed list plus optional text. Private; the reported person is never told. Stored for a future admin panel; no admin UI now.
- Block from a chat: neither side can message the other, neither sees the other's rides in search, neither can book the other's rides. The blocked person is not told. An existing trip between them is not cancelled; the app warns about that. Unblock from Data and privacy.
- All of it enforced on the server, with tests.

## Bundle 2: search and ride management

### Find and results
- Calendar date picker for any future date; "Use my current location" for From (one-time read).
- Sort: earliest departure (default), lowest price, nearest pickup.
- Filters: instant booking, max 2 in the back, pets allowed. "Clear filters".
- Each result shows "Pickup X km from you": distance from the searched From point to the ride's pickup point, rounded to the nearest 0.5 km so it cannot be used to locate the spot.
- Ride alert: from an empty result the passenger saves an alert (from, to, date, seats). When a matching ride is published they get a push and the app shows it on the Search tab. Alerts can be listed and deleted and expire after their date.

### Ride rules
- Owner sets at publish: pets (allowed, ask first, not allowed), smoking (not allowed, breaks outside, allowed), max 2 in the back. Shown on results and ride detail. Information only.

### Editing and cancelling
- No live bookings: editable as today.
- With live bookings: date and time can change until `RIDE_EDIT_CUTOFF_HOURS` before departure; seats can go up, never below what is booked; price, pickup, drop and route cannot change. Booked passengers get a push and a system message in their chat. A passenger who cancels after such a change takes no reliability hit.
- Optional reason when an owner cancels a ride or a passenger cancels a booking (fixed list), stored.

### Small publish and rides items
- After publishing, offer the return ride: the wizard opens pre-filled with the ends swapped, same seats, price and rules.
- Share a ride through the phone's share sheet as text (route, date, time, price, seats). No link yet.
- Your rides (owner): totals for money earned from completed bookings, passengers carried, km driven.
- A passenger can add a short note to a booking request; the owner sees it on the request card.

## Bundle 3: trust signals

### Reliability
- Per user: commitments kept ÷ commitments made. A commitment is a confirmed booking (passenger) or a ride with at least one confirmed booking (owner). It is broken by a cancel inside `LATE_CANCEL_HOURS`, except cancels caused by account closure or made after the owner changed the time.
- Shown as "Reliability 98% · turned up for 124 of 126 rides" on profile, results and detail. Users with no commitments show "New".

### Profile
- Bio (300 characters), languages spoken, travel preferences (chat, music, pets, smoking), a completeness meter, totals as passenger and as owner. The public profile shows bio, languages, preferences, reliability and rating.

### Ratings
- Tags on a rating from a fixed list (different lists for rating an owner and rating a passenger).
- "Did you feel safe the whole way?" Yes or No. No creates a private report and is never shown to the other person.
- Ratings page for a user: average, count per star, share of each tag, written comments, "X of Y passengers rated", and one public reply per rating from the rated person. Double-blind reveal stays as built.

### Smaller items
- Quick-message chips when messaging an owner before booking.
- Safety centre (Profile → Safety): trusted contacts (up to 3, name and phone, stored only), "Call 112" opening the phone dialer, report a past ride, link to Data and privacy.

## Out of scope
Payments and the pay step, Govt ID and selfie, Sakhi, booking for someone else, milestones and gifts, dark theme, no-show handling, SOS desk, family share link, masked calls, email login, stopovers, night-ride rules, Humsafar list, thank-you wall, message filtering, admin panel, audio recording.

## Standing rules
- Backend layering: `routes -> handler -> service (interface) -> repo (interface)`, shared `internal/platform/httpx`, error envelope unchanged. sqlc + goose; new migration files only.
- `docs/api/openapi.yaml` is the contract, owned by the backend lead; every change is reported up.
- Everything keeps working with the dev modes on and with no Google Maps key.
- Existing behaviour and tests from phase 1 and 2a keep passing, including the fee-on path.
- Commits as the repo's configured git user. No secrets. Nothing is pushed. Agents never get `--permission-mode`.
