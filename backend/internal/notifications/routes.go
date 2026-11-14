package notifications

import "github.com/Achno2k/sahyatri/backend/internal/platform/jobs"

// Register adds the send_push job handler. This module has no HTTP routes.
func Register(worker *jobs.Worker, svc Service) {
	worker.Register(KindSendPush, handleSendPush(svc))
}
