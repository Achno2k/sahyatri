-- name: GetOrderAmountByGatewayID :one
SELECT amount_paise FROM payment_orders WHERE gateway_order_id = $1;

-- name: GetOrderByGatewayID :one
SELECT * FROM payment_orders WHERE gateway_order_id = $1;

-- name: LockRefund :one
SELECT rf.*, pa.gateway_payment_id
FROM refunds rf JOIN payment_attempts pa ON pa.id = rf.payment_attempt_id
WHERE rf.id = $1 FOR UPDATE OF rf;

-- name: SetRefundSubmitted :exec
UPDATE refunds SET status = 'submitted', gateway_refund_id = $2, next_retry_at = NULL, last_error = NULL WHERE id = $1;

-- name: SetRefundSucceeded :exec
UPDATE refunds SET status = 'succeeded', gateway_refund_id = coalesce(gateway_refund_id, sqlc.narg(gateway_refund_id)), next_retry_at = NULL, last_error = NULL
WHERE id = sqlc.arg(id);

-- name: SetRefundFailed :exec
UPDATE refunds SET status = 'failed', retry_count = retry_count + 1, next_retry_at = $2, last_error = $3 WHERE id = $1;

-- name: SetRefundSucceededByGatewayID :exec
UPDATE refunds SET status = 'succeeded', next_retry_at = NULL, last_error = NULL WHERE gateway_refund_id = $1;

-- name: UpsertWebhookEvent :one
-- A repeat delivery returns the stored row; processed_at tells whether it still needs processing.
INSERT INTO webhook_events (id, provider, event_id, type, payload) VALUES ($1, $2, $3, $4, $5)
ON CONFLICT (event_id) DO UPDATE SET event_id = EXCLUDED.event_id
RETURNING id, processed_at;

-- name: SetWebhookEventProcessed :exec
UPDATE webhook_events SET processed_at = now() WHERE id = $1;

-- name: ListOrdersToReconcile :many
-- Orders whose captures we may have missed, 5 min past the hold and for 2 days after creation:
-- still unpaid, or on a terminal booking (a further capture there must be refunded).
-- Keyset batches by id so old abandoned orders cannot starve newer ones.
SELECT po.* FROM payment_orders po JOIN bookings b ON b.id = po.booking_id
WHERE po.gateway_order_id IS NOT NULL
  AND (po.status = 'created' OR b.status IN ('expired', 'declined', 'cancelled'))
  AND b.hold_expires_at < now() - interval '5 minutes'
  AND po.created_at > now() - interval '2 days'
  AND po.id > sqlc.arg(after)
ORDER BY po.id LIMIT 100;

-- name: ListRefundsToSubmit :many
SELECT id FROM refunds
WHERE (status IN ('requested', 'failed') AND next_retry_at <= now())
   OR (status = 'submitted' AND updated_at < now() - interval '15 minutes')
ORDER BY created_at LIMIT 100;

-- name: EnsureReconcileJob :exec
INSERT INTO jobs (id, kind, payload, run_at)
SELECT $1, 'reconcile_payments', '{}', now()
WHERE NOT EXISTS (SELECT 1 FROM jobs WHERE kind = 'reconcile_payments' AND done_at IS NULL);
