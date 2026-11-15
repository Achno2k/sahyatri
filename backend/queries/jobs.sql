-- name: EnqueueJob :exec
INSERT INTO jobs (id, kind, payload, run_at) VALUES ($1, $2, $3, $4);

-- name: ClaimJob :one
-- Claims one due job. A job locked for over 5 minutes is treated as abandoned (crashed worker).
UPDATE jobs SET locked_at = now(), attempts = attempts + 1
WHERE id = (
  SELECT j.id FROM jobs j
  WHERE j.done_at IS NULL AND j.run_at <= now()
    AND (j.locked_at IS NULL OR j.locked_at < now() - interval '5 minutes')
  ORDER BY j.run_at
  LIMIT 1
  FOR UPDATE SKIP LOCKED
)
RETURNING id, kind, payload, attempts;

-- name: CompleteJob :exec
UPDATE jobs SET done_at = now(), locked_at = NULL, last_error = NULL WHERE id = $1;

-- name: RetryJob :exec
UPDATE jobs SET locked_at = NULL, last_error = $2, run_at = $3 WHERE id = $1;
