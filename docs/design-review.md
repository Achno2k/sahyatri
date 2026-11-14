# Phase 1 design review

## Round 1

What this change does: The draft describes a Flutter carpool app backed by one Go service, Postgres, Redis and Razorpay. Passengers pay only the platform fee in-app, while booking requests reserve seats.

- Reviewed `docs/system-design.md` and `docs/sahyatri-design.png`.
- This is a design review, not a code review. Findings identify missing contracts, not proven implementation bugs.
- Assumed a small launch with concurrent requests, mobile retries, process restarts and delayed or repeated provider callbacks. These failures happen even with one server.
- Excluded all features listed as out of scope.
- No implementation, worker configuration, tests or Git repository exists here. A commit hash is therefore unavailable.

## Must fix before implementation

### 1. P0: Define what proves that a fee was paid

Reference: `system-design.md:35,61`; diagram booking flow.

- What this is: The flow moves from checkout to a booking, but never defines a trusted payment transition.
- Problem: Trusting a checkout success response lets a modified client confirm an unpaid booking. An authentic payment for another booking, a different amount, or an authorization that was never captured must not confirm this booking either.
- Fix: Create Razorpay orders on the server from an immutable fee quote. Verify checkout signatures using the stored order ID, verify webhook signatures over the raw body, and validate order, payment, payer mapping, amount and currency against server records. Choose a capture policy. Only verified captured funds may advance a live booking. Treat client success as a prompt to verify, never as payment proof.
- If skipped: Seats can be confirmed without the required fee, or a passenger can pay without receiving a valid booking.

### 2. P1: A ride row lock is not a booking state machine

Reference: `system-design.md:34-39,58,60-61`.

- What this is: Three tables have unspecified `status` fields. Only the seat counter's row lock is described.
- Problem: Acceptance and timeout can both read a pending booking. One confirms it while the other releases its seats and requests a refund. Duplicate decline or cancellation can also release the same seats twice, even if each counter update uses a ride lock.
- Fix: Specify enums and allowed transitions. A small starting set is rides `scheduled/in_progress/completed/cancelled`, bookings `awaiting_payment/pending_approval/confirmed/declined/expired/cancelled`, and payment attempts `created/authorized/captured/failed`. Refunds need their own state. Every transition must lock the ride then affected bookings in a consistent order, recheck state and deadlines, and atomically change booking state, inventory and durable work. Instant bookings skip approval. Only a successful transition out of an inventory-holding state releases seats; terminal bookings never revive.
- If skipped: Overbooking, paid-but-expired confirmations and incorrect seat counts remain possible.

### 3. P1: Checkout holds and approval holds need different deadlines

Reference: `system-design.md:35-39,60`.

- What this is: A pending request holds seats for up to 12 hours, but there is no checkout state or defined start for that clock.
- Problem: Holding before payment lets abandoned checkouts exhaust a ride for 12 hours. Holding only after payment allows two passengers to pay for the last seat. A request made one hour before departure can remain pending long after the car leaves. A late capture can arrive after either deadline.
- Fix: Reserve capacity atomically before starting checkout, using a short persisted checkout deadline. After verified capture, move to confirmed or pending approval. Set the approval deadline to the earlier of 12 hours after the defined approval start and a documented pre-departure cutoff. Reject requests after that cutoff. Enforce deadlines in request handlers as well as the expiry worker. A capture received after expiry must create a refund obligation, never take seats back. Limit concurrent unpaid holds per user and rate-limit booking attempts.
- If skipped: Abandoned checkouts block legitimate passengers, or late payments produce invalid bookings.

### 4. P1: Retried requests must not create new bookings or charges

Reference: `system-design.md:60-61`.

- What this is: Neither booking creation nor payment-order creation has an idempotency contract. Idempotency means a repeated request returns the original result instead of doing the action again.
- Problem: A passenger taps twice or loses the response after the server commits. A retry creates a second booking and order, holds twice the seats, or results in two captured fees. A single `gateway_payment_id` field can hide the second charge if overwritten.
- Fix: Persist a unique client request key scoped to passenger and operation, with a request-body hash and original result. Add a partial unique constraint for one active booking per ride and passenger; use `seats` for a group. Represent a provider order separately from its payment attempts, since retries can produce several attempts for one order. Never overwrite an attempt. Make provider order IDs unique on order records and provider payment IDs unique on attempt records. Select at most one captured attempt to fund a booking and refund extra captures. After ambiguous provider-call failures, reconcile the existing attempt before creating another order.
- If skipped: Normal mobile retries can reserve or charge twice.

### 5. P1: Refunds need a durable obligation, not one ID on payments

Reference: `system-design.md:37,61`.

- What this is: Decline, driver cancellation and timeout promise refunds, but the schema only stores `gateway_refund_id` and one payment status.
- Problem: The server commits a decline and crashes before calling Razorpay. Or Razorpay accepts a refund and the response is lost. The first case loses the refund; blind retry in the second can duplicate it. A submitted refund can later fail without any stored work to revisit it.
- Fix: In the booking transition transaction, insert a unique refund obligation for each refundable captured payment. Store payment ID, integer amount in paise, currency, reason, `requested/submitted/succeeded/failed` state, timestamps, retry time/count, provider refund ID and last error. Keep refund attempts when a new submission is needed. A worker submits and reconciles refunds. Use provider idempotency only where guaranteed by the chosen API; after an ambiguous outcome, query provider state before resubmitting. Never exceed the captured refundable amount. Show refund pending separately from refund completed.
- If skipped: Passengers lose promised refunds, and the developer cannot reliably distinguish pending, failed and completed refunds.

### 6. P1: Webhook handling needs replay safety and reconciliation

Reference: `system-design.md:19,25,61`; diagram external callbacks.

- What this is: Razorpay is listed, but there is no callback processing or recovery contract.
- Problem: The app closes before checkout verification, a webhook arrives twice, `authorized` arrives after `captured`, or delivery stops while the server is down. The database can remain unpaid forever, regress a captured payment, or enqueue the same refund twice.
- Fix: After signature verification, durably record events with a unique provider event ID before acknowledging them. Process events with state guards and unique financial effects; accept out-of-order delivery without regressing state. Run periodic provider reconciliation for unresolved orders, payment attempts and refunds, including terminal bookings that may still receive captures. Retain enough provider references and timestamps to match every charge to its booking. Alert on old unresolved money states.
- If skipped: Callback delivery determines whether money is recorded correctly, and missed events leave permanent financial errors.

### 7. P1: There is no durable scheduler for expiry and other deferred work

Reference: `system-design.md:18,25,37,51`; architecture diagram.

- What this is: Timeouts, refunds, pushes and delayed rating visibility need work after the HTTP request has ended. Redis is only specified for OTP, cache and pub/sub.
- Problem: An in-memory 12-hour timer disappears on deploy. A paid request then holds seats indefinitely and never gets its timeout refund. Redis pub/sub cannot recover a job missed during downtime.
- Fix: Use Postgres-backed due work and an outbox, a table of work written in the same transaction as the business change. A small worker loop in the same Go deployment is enough. Persist deadlines, claim batches with database locks, retry with backoff and resume overdue work after restart. Booking transitions must still enforce deadlines if the worker is late. Treat FCM as a hint; the API remains the source of booking state.
- If skipped: Restarts break the 12-hour promise and silently drop post-commit work.

### 8. P1: Cancellation has a product-contract conflict

Reference: task brief versus `system-design.md:37` and the diagram refund banner.

- What this is: The brief says the request-time fee is refunded on decline, cancel or timeout. Both design files explicitly exclude passenger cancellation.
- Problem: A passenger cancels an unaccepted request expecting the brief's refund, but the implementation retains the fee according to the draft. Partial cancellation and cancellation during checkout are also undefined.
- Fix: Resolve passenger cancellation explicitly before implementation. Write a table covering passenger cancellation, driver cancellation, decline, checkout expiry, approval expiry and late capture for both booking modes. Define outcomes before and after capture and confirmation. For phase 1, make cancellation all-or-nothing for a multi-seat booking. Persist `cancelled_by`, `cancel_reason` and timestamps; do not infer refund eligibility from a generic cancelled status. Driver cancellation must terminate all affected live bookings and record refund obligations atomically with the inventory changes.
- If skipped: Implementation and customer promises disagree about money.

### 9. P1: Capacity and ownership need enforceable database rules

Reference: `system-design.md:57-60`.

- What this is: The schema names columns but leaves their validity and relationships unspecified.
- Problem: Zero or negative requested seats can increase inventory. `seats_left` can exceed `seats_total`. A foreign key to `vehicles.id` alone permits a ride to name another user's vehicle. A driver can request their own ride unless explicitly rejected.
- Fix: Add `NOT NULL` to required fields; checks for `bookings.seats > 0`, positive ride capacity, and `0 <= seats_left <= seats_total`. Define whether vehicle seats includes the driver, then cap offered passenger seats accordingly. Enforce vehicle ownership with a composite relationship or a locked service check. Check self-booking, vehicle capacity and ride eligibility in the booking/publishing transaction. Constrain booking modes and statuses. Restrict deletion of rides, users and payments with financial history instead of cascading that history away. Document the invariant that held plus confirmed seats plus available seats equals total capacity, and test every transition against it.
- If skipped: Invalid rows can bypass the row-locking strategy and corrupt capacity or ownership.

### 10. P1: Accepted booking terms must not change under a passenger

Reference: `system-design.md:35,40-41,58-61`.

- What this is: Rides are mutable records. Bookings snapshot a seat price and fee, but units, totals and the ride-edit policy are absent.
- Problem: After a passenger pays, the owner can change departure time, route, vehicle or price unless changes are restricted. A currency or per-seat versus total interpretation mismatch can also create the wrong Razorpay amount.
- Fix: Specify all money as nonnegative integer paise plus currency, never floating point. Define `seat_price` as a per-seat snapshot and `fee` as a total or per-seat amount unambiguously; persist the exact charged fee total. Once a live hold or booking exists, reject material ride edits in phase 1. Require cancellation and republishing instead, with the specified refunds. Keep booking mode, quoted amounts and material terms fixed through payment retries.
- If skipped: The passenger can pay for a trip or fee that differs from the one confirmed.

### 11. P1: Account linking can attach an identity to the wrong user

Reference: `system-design.md:28-29,54-55`.

- What this is: One account can have several login providers. `provider_uid` alone is globally unique, and phone is both required and collected after social signup.
- Problem: Identical subject strings from different providers collide under `provider_uid UQ`. Matching accounts by an unverified email or a client-supplied phone can take over an existing account. Requiring a non-null phone at account creation conflicts with the social signup flow.
- Fix: Use unique `(provider, provider_uid)` from server-verified Google/Apple token claims, validating issuer, audience, expiry and the flow's nonce. Normalize phone numbers to E.164 and keep them nullable during onboarding, with `phone_verified_at`. A verified phone may belong to only one user. Define an explicit linking/duplicate-account flow that requires proof of the existing account; never auto-link by email. Gate publishing, requesting and pre-booking messaging on the chosen verified-phone/onboarding policy. Handle uniqueness races transactionally.
- If skipped: Legitimate sign-ins fail or one user gains access to another user's bookings and messages.

### 12. P1: OTP storage alone does not protect login

Reference: `system-design.md:18,28-29`.

- What this is: Redis is named for OTPs, but issuance, verification and abuse limits are not defined.
- Problem: Unlimited verification guesses defeat a short numeric OTP. Unlimited resends create SMS cost abuse. Two concurrent verifications can reuse a code if checking and consuming it are separate operations.
- Fix: Define short expiry, a strict attempt limit, resend cooldown, and send/verify limits per normalized phone and IP. Bind each challenge to phone and purpose, such as login versus linking or phone change. Atomically verify and consume once, invalidate superseded challenges, and store a keyed digest rather than a plaintext OTP. Do not log OTPs or tokens. Fail closed when the OTP store is unavailable.
- If skipped: Attackers can brute-force accounts or generate an SMS bill.

### 13. P1: Refresh rotation lacks expiry, revocation and retry behavior

Reference: `system-design.md:30-31,56`.

- What this is: `devices` stores only the latest refresh-token hash. Secure hashing and mobile secure storage are sensible, but do not define the session lifecycle.
- Problem: Without server-side expiry a stolen refresh token can live indefinitely. Concurrent refreshes race, and a lost rotation response leaves the real client holding a now-invalid token. Logout and token-reuse detection have no stored state.
- Fix: Add a session/family ID, creation/expiry/last-used timestamps, revocation state and sufficient previous-token/replacement metadata for the selected reuse policy. Rotate with a transaction or compare-and-swap. Serialize refresh on the client and choose either a short, bounded retry mechanism for the same rotation or explicit reauthentication after ambiguous failures. Define logout, logout-all and family revocation. Validate JWT algorithm, issuer, audience, subject and expiry; document that stateless access tokens remain usable for up to 15 minutes after logout unless a server check is added. Apply an expiry/revalidation policy to long-lived WebSockets too.
- If skipped: Sessions can persist forever, break during normal retries, or remain usable after the user believes they signed out.

### 14. P1: Roles are not resource authorization

Reference: `system-design.md:7,25,46-48,57-64`.

- What this is: One user may be both owner and passenger, but there is no access-control contract for individual records or response fields.
- Problem: Authentication alone does not stop a passenger accepting another user's booking, reading a guessed conversation ID, attaching another user's payment, or fetching private phone and birth-date fields from ride detail.
- Fix: Write a short endpoint/operation permission table. Derive acting user and sender from the session, not request fields. Only the ride driver can accept, decline or cancel their ride; only the booking passenger can perform passenger actions. Conversation participants are the ride driver and that conversation's passenger, with no booking required. Check membership for every history request, socket subscription and message send. Restrict payment access to the payer and safe role-specific booking views. Use public profile response types that omit phone, DOB, auth/session data and gateway details. Restrict photo uploads to the caller's keys with size/type limits.
- If skipped: Guessing record IDs exposes private data or changes someone else's trip and money state.

### 15. P1: Stop-based search contradicts full-route-only bookings

Reference: `system-design.md:40,44,58-59`.

- What this is: Search matches any `ride_stops`, while booking explicitly disallows partial routes.
- Problem: A Delhi-to-Jaipur ride with a Gurgaon stop appears for Gurgaon-to-Jaipur even though that passenger cannot buy the displayed segment. Two independent stop matches can also return a ride travelling in the reverse order, or duplicate one ride several times.
- Fix: For phase 1, match only the first and last stops and label pickup/drop-off as the full route. Use `geography(Point,4326)` and bounded `ST_DWithin` radii in meters. Filter scheduled, future departures and sufficient seats, deduplicate rides, and paginate with a stable key such as departure plus ID. Interpret date filters as an explicit India-time interval and store instants as `timestamptz`. If intermediate stops remain, require unique `(ride_id, seq)` and ordered stop times, but do not sell or advertise partial journeys.
- If skipped: Search advertises trips that cannot be booked as shown, including wrong-direction results.

### 16. P1: Chat needs persistence, deduplication and reconnect history

Reference: `system-design.md:46-48,62-63`.

- What this is: WebSockets and Redis pub/sub provide live transport, not durable delivery. The diagram correctly includes a messages table, but does not define the write/acknowledgement flow.
- Problem: If a message is broadcast before commit, the receiver sees a message that can disappear. If an acknowledgement is lost, a retry duplicates it. If the receiver reconnects after missing pub/sub events, those messages never arrive without history retrieval.
- Fix: Enforce unique `(ride_id, passenger_id)` conversations. Persist before acknowledging and emitting events. Add a client-generated message key unique per sender/conversation, bounded nonempty body and server timestamp. Serialize appends by locking the conversation row and assigning an increasing per-conversation message sequence with unique `(conversation_id, seq)`. Use that sequence for history and reconnect cursors, so concurrent commits cannot hide a late-committing message behind an already-consumed cursor. Maintain `last_message_at` in the write transaction. Set connection, message-size and send-rate limits, particularly because messaging precedes booking. Pub/sub and FCM should only announce durable messages; clients must recover them from Postgres.
- If skipped: Messages vanish or duplicate during ordinary mobile disconnects.

### 17. P1: Double-blind ratings lack eligibility and a fixed deadline

Reference: `system-design.md:50-51,54,64`.

- What this is: `visible_at` exists, but the seven-day clock, eligible parties and completion transition are undefined.
- Problem: A cancelled passenger can rate an unrelated user unless constrained. Starting seven days from the first rating leaves the review window open indefinitely. Updating `users.rating_avg` from hidden ratings reveals the supposedly private score before publication.
- Fix: Define a server-controlled ride completion rule and `completed_at`; do not let the client mark any booking eligible. Allow only confirmed participants on completed rides to rate their counterpart. Add unique `(booking_id, rater_id)`, a `stars BETWEEN 1 AND 5` check, self-rating rejection and participant checks. Anchor a documented review window to completion. Keep one submitted rating immutable in phase 1, reveal both when both are submitted or reveal existing ratings at the fixed deadline, and compute public averages/counts from visible ratings only. Apply visibility filtering to every API and aggregate.
- If skipped: Ratings can be forged or exposed early, defeating the stated trust mechanism.

## Should fix in the implementation plan

### 18. P2: Required indexes and audit timestamps are missing

Reference: `system-design.md:53-64`.

- What this is: Only primary IDs and two unique fields imply indexes. PostgreSQL does not automatically index the referencing side of a foreign key.
- Problem: Each expiry scan can walk every historical booking, conversation history can sort all messages, and radius search can scan all stops. Missing creation/update and transition timestamps also make payment incidents hard to trace.
- Fix: Specify a minimal index set: GiST on stop geography; unique `(ride_id, seq)`; a scheduled-ride index beginning with `depart_at`; partial booking deadline indexes for holding states; booking lists by passenger/creation and ride/status; the active-booking and provider-ID uniqueness from findings 4 and 11; message history by unique `(conversation_id, seq)`; conversation lists by passenger/last-message time; and due-work/refund retry indexes. Index other foreign keys used for joins or deletion checks. Add `created_at` and `updated_at` to mutable records and explicit paid, accepted, expired, cancelled and refunded timestamps where needed. Verify the actual SQL with `EXPLAIN` on a modest seeded dataset, rather than adding every possible index.
- If skipped: Routine queries slow as history grows, and support cannot reconstruct event order.

### 19. P2: The fair-share cap is not an implementable pricing rule yet

Reference: `system-design.md:41,57-60`.

- What this is: The draft names fuel, tolls and running cost, but supplies no formula, inputs or rounding policy.
- Problem: Dividing by offered seats gives a different cap from dividing by all occupants including the driver. A driver can change the cap by changing the offered seat count or entering arbitrary distance/cost inputs. The same trip can therefore receive inconsistent enforcement.
- Fix: Before implementing automatic enforcement, define one versioned formula, trusted route distance, cost inputs, occupancy denominator, rounding, and the behavior when route/cost data is unavailable. Persist the quote inputs/version and capped amount at publication. Get the India-specific legal premise checked separately; a cost formula alone is not proof that the service or ride is legally permitted. Do not build a configurable pricing engine for phase 1.
- If skipped: The published cap cannot be reproduced or relied on as a product rule.

### 20. P2: Redis coordination and interface layers exceed the stated launch needs

Reference: `system-design.md:8,17-25,48`; architecture diagram.

- What this is: A single modular monolith is a good fit. Cross-instance chat pub/sub and an interface at every service boundary add work before multiple API replicas are actually required.
- Problem: A solo developer must now diagnose Postgres, Redis and WebSocket coordination for a one-instance launch. Redis failure can break OTP, search and chat together if their failure policies are not separated. Mandatory single-implementation interfaces add mocks and wiring without resolving a current boundary.
- Fix: Start with one API instance, a local connection registry for live chat, Postgres history and a database worker loop. Keep Redis for OTP/rate limits if it simplifies those operations; defer search caching and cross-instance pub/sub until needed. OTP failures must fail closed; optional cache/live fan-out failures must not invalidate durable bookings or messages. Keep Go modules as packages and introduce interfaces at provider/test boundaries rather than automatically at every layer. Keep the shared HTTP error/validation package.
- If skipped: The first release takes longer and has more failure combinations without serving an identified need.

### 21. P2: Money-bearing data has no recovery or operational plan

Reference: `system-design.md:18-20,25,61`; deployment diagram.

- What this is: Hosting is undecided and the draft has no database recovery, migration or money-failure observability plan.
- Problem: Losing the database can erase the mapping from real Razorpay captures to refund obligations. A backup that exists but cannot be restored does not recover that mapping. Repeated failed refunds can remain invisible.
- Fix: Before taking live payments, select durable Postgres hosting with automated backups and a tested restore. Record the tolerated data-loss window and how provider reconciliation repairs gaps. Version schema migrations, keep secrets outside source and logs, and use structured correlation IDs for booking, payment and refund work. Monitor stale holds, inventory invariant failures, unmatched captures, refund age/failures and webhook/worker failures. A few documented operational commands are enough; this does not require another product feature.
- If skipped: A small outage or unnoticed refund failure becomes a financial data-loss incident.

## Acceptance checks to carry into implementation

These are design-level checks, not tests run against existing code:

- Two passengers race for the last seat: only one live hold exists and inventory stays valid.
- Accept races timeout, passenger cancellation and driver cancellation: one valid terminal outcome, one inventory release, and only the required refund obligations.
- A duplicate request returns the same booking; a duplicate or late capture cannot create another booking or revive an expired one.
- Checkout is abandoned, payment verification is interrupted, callbacks are lost/reordered/repeated, and the process restarts at every payment/refund boundary: reconciliation reaches the correct final money state.
- A refund submission succeeds but its response is lost: retry does not create a second refund.
- Departure is near: approval cannot remain pending after the cutoff. Instant bookings never wait for owner approval.
- Concurrent OTP use, identity linking and refresh rotation preserve one valid account/session result without bypassing verification.
- Guessed booking/conversation IDs cannot expose or mutate another user's data. Reconnected chat retrieves each committed message once in order.
- Search never returns a reverse or unbookable partial route. India-date boundaries and radius units are tested explicitly.
- Hidden ratings do not affect public responses or aggregates. A restored database can resume pending money work.

## Decision

- Not ready to implement the full booking/payment flow. Fix findings 1-17 in the design first; schedule 18-21 before live launch.
- Keep Flutter, the Go modular monolith, Postgres/PostGIS and the external payment provider. No microservices, event broker or separate search engine is needed for phase 1.
- Not checked: executable behavior, Razorpay account/API-specific guarantees, legal compliance, operating costs or restore performance. No code or tests exist here, and the excluded feature list was not reviewed.

Reviewed: unavailable, this folder is not a Git repository.
Verdict: fix 1-17 first.

## Round 2

- Reviewed `docs/system-design.md`, `docs/lld.md` and round 1. Design only, no code or tests exist.
- Assumed one instance with concurrent requests, mobile retries and worker restarts. Kept all owner decisions in the brief unchanged.
- Round 1 resolved at design level: **1, 5, 6, 7, 11, 12, 15, 16**.
- Round 1 partly resolved: **2, 3, 4, 8, 9, 10, 13, 14, 17**, with remaining bugs below. None is wholly unaddressed.

### Must fix

18. **Ride cancellation misses unpaid holds.** `lld.md:151-162` only cancels pending or confirmed bookings when the driver cancels. A passenger already checking out can then capture within the hold window and confirm against the cancelled ride. Fix: atomically cancel every inventory-holding booking, including `awaiting_payment`, release once, and refund any subsequent capture. Define passenger cancellation during checkout too. Remaining round 1: 2, 8.

19. **Checkout can cross the departure or approval cutoff.** `lld.md:140-153` allows an instant checkout one minute before departure to capture nine minutes after it. An approval checkout can similarly cross the five-hour cutoff and enter approval with an already-past deadline. Fix: bound the effective capture deadline by departure for instant rides and departure minus five hours for approval rides. Check current ride eligibility under the ride lock before applying capture, and expire/refund instead of confirming or creating overdue approval. Remaining round 1: 2, 3.

20. **Order creation still has an ambiguous-retry hole.** `lld.md:90-104,151,175` has no request fingerprint or unique order-per-booking rule. A crash after Razorpay creates an order but before its ID is saved leaves a retry able to create another order, and reconciliation cannot fetch the first by its missing ID. Fix: persist the booking request fingerprint and order-creation intent first, use a stable provider correlation reference with a documented lookup/recovery path, and reuse the existing order on retries. Reject reuse of an idempotency key with different input. Remaining round 1: 4.

21. **Capacity and vehicle ownership remain unenforced.** `lld.md:59-104` defines checks but omits `NOT NULL` on required capacity, booking, money and state fields. PostgreSQL checks accept NULL. It also never constrains `ride.driver_id` to the vehicle owner or caps offered seats at vehicle capacity. Fix: explicitly mark required columns non-null, constrain nonnegative amounts, and enforce vehicle ownership, availability and capacity with a locked publishing/edit check or composite relationship. Remaining round 1: 9.

22. **The ride-edit lock does not freeze the vehicle.** `lld.md:59-63,169-172,239` allows a vehicle PATCH or soft delete even when a booked ride references it. Changing its plate/model/seats changes accepted trip terms without editing the ride, and can reduce capacity below sold seats. Fix: snapshot vehicle terms on the ride or reject material vehicle changes/deletion while booked rides depend on it. Serialize this check with booking creation. Remaining round 1: 9, 10.

23. **Authorization still omits exposed operations and writable fields.** `lld.md:191-201,235-239` gives no permission rule for vehicle CRUD or `GET /rides/{id}/bookings`, and no PATCH `/me` field allowlist. Merely deriving the caller from the session does not stop another user reading the passenger list or changing a vehicle; trusting profile fields could bypass phone onboarding. Fix: require vehicle ownership and driver-only booking lists, and allowlist profile inputs. Phone verification, onboarding state and rating aggregates must be server-controlled. Remaining round 1: 14.

24. **Refresh recovery cannot implement the promised policy with these records.** `lld.md:53-57,188` retains only current and previous hashes. After two rotations an older random token cannot be mapped to its family for revocation; hashes also cannot reproduce the replacement token after a lost response. Fix: retain consumed-token hashes linked to the family, an explicit grace deadline and a recoverable bounded retry result. Alternatively choose serialized refresh with reauthentication after an ambiguous result and remove the unsupported recovery promises. Remaining round 1: 13.

25. **Completion can run for an obsolete or cancelled ride.** `lld.md:169-172,222-235` permits time edits before bookings exist, but never invalidates the original completion job or guards against cancelled status. Its old job can complete a rescheduled ride before departure, or overwrite cancellation. Fix: check current ride status and the current computed due time under the ride lock; reschedule stale work and make completion idempotent. Also scope the inventory invariant at line 164 to live rides or count completed seats: the specified completion transition otherwise violates it. Remaining round 1: 2, 17.

26. **Concurrent ratings can leave visibility and averages wrong.** `lld.md:215-220` does not serialize submissions or aggregate updates. Two counterpart ratings can each miss the other's uncommitted row and stay hidden; two reveals for the same ratee can each compute an incomplete average and overwrite the cache. Fix: lock the booking around submission and the both-rated decision. Lock affected user rows in a fixed order before recomputing their aggregates, in the same transaction as reveal. Remaining round 1: 17.

- Not ready to implement the booking/payment flow until these contracts are fixed.
- Not checked: executable behavior, provider API guarantees, legal compliance or operational readiness.

Reviewed: unavailable, this folder is not a Git repository.
Verdict: fix 18-26 first.

## Round 3

- Re-read the updated `docs/lld.md` against findings 18-26. Design review only; no implementation or tests.
- Resolved: **18** unpaid cancellation transitions, **19** bounded holds and capture eligibility, **20** request hashes and persisted order intent with receipt recovery, **21** required-field/capacity/ownership checks, **22** vehicle snapshots, **23** endpoint permissions and profile allowlist, **25** guarded completion and scoped inventory invariant, **26** serialized rating submission and reveal.
- Partly resolved: **24**. Token history now identifies old tokens and the revised flow permits recovery, but its retry limit is not enforceable as written.

### Must fix

24. **Refresh grace still permits repeated replay.** `lld.md:59-62,202-204` stores only `consumed_at`, yet promises to accept a consumed token only once more. Multiple replays inside 60 seconds are indistinguishable. If the general refresh step rewrites `consumed_at`, replay every 50 seconds can extend that grace indefinitely. Fix: keep first consumption immutable, add an atomic `retry_used_at` or equivalent retry counter, and consume that single grace allowance under the session lock. Check session expiry/revocation before issuing either replacement.

27. **The new NOT NULL default breaks lifecycle records.** `lld.md:9,81,111,124-128` leaves ride cancellation/completion timestamps, payment capture time and job lock/completion timestamps unmarked. New rides and authorized payments cannot represent their actual state; `jobs.done_at` cannot be NULL even though the worker's due-work index requires it. Fix: explicitly mark lifecycle timestamps NULL until their event occurs, especially `rides.cancelled_at`, `rides.completed_at`, `payment_attempts.captured_at`, `jobs.locked_at` and `jobs.done_at`. Audit other initially absent fields such as `last_error` rather than inserting fake values.

- Not ready to implement until 24 and 27 are fixed. Provider API guarantees remain unverified; receipt recovery must be checked against the chosen Razorpay API.

Reviewed: unavailable, this folder is not a Git repository.
Verdict: fix 24 and 27 first.

## Round 4

- Checked only fixes 24 and 27 and their immediate effects in `docs/lld.md`.
- **24 resolved:** immutable `consumed_at` bounds grace; `retry_used`, updated under the session lock, permits only one retry. Further replay revokes the session.
- **27 resolved:** explicit nullable lifecycle columns now permit new rides, uncaptured payments and unfinished jobs without fake timestamps.
- No new bugs found in these edits. Ready to implement the reviewed design, not approval for live payments. No executable behavior tested.

Reviewed: unavailable, this folder is not a Git repository.
Verdict: Ship.
