package notifications

import (
	"context"
	"encoding/json"
	"fmt"
)

// handleSendPush is the send_push job handler.
func handleSendPush(svc Service) func(ctx context.Context, payload json.RawMessage) error {
	return func(ctx context.Context, payload json.RawMessage) error {
		var p Push
		if err := json.Unmarshal(payload, &p); err != nil {
			return fmt.Errorf("send_push payload: %w", err)
		}
		return svc.Send(ctx, p)
	}
}
