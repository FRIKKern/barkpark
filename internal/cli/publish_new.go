package cli

import (
	"context"
	"errors"
	"fmt"

	"github.com/FRIKKern/barkpark/internal/firstpublish"
)

// newDocTarget is where a setup command publishes documents it wrote itself.
func newDocTarget(base, dataset string, headers map[string]string) firstpublish.Target {
	return firstpublish.Target{
		Base: base, Dataset: dataset,
		Do: func(_ context.Context, method, u string, body []byte) (int, []byte, error) {
			h := map[string]string{}
			for k, v := range headers {
				h[k] = v
			}
			if body != nil {
				h["Content-Type"] = "application/json"
			}
			return doRequest(method, u, h, body)
		},
		Screen: func(status int, body []byte) error { return builtinWriteReceiptErr("publish", status, body) },
	}
}

// publishRefusedError is the server's refusal of one document.
type publishRefusedError struct {
	id     string
	status int
	ae     apiError
}

func (e *publishRefusedError) Error() string {
	return fmt.Sprintf("%s: status %d: %s", e.id, e.status, e.ae.errorMessage())
}

// publishNewDoc creates and publishes doc when it is new. A document that is
// already there is never changed; the outcome says how it stands.
func publishNewDoc(t firstpublish.Target, doc map[string]any) (firstpublish.Outcome, error) {
	outcome, err := t.Publish(context.Background(), doc)
	var refused *firstpublish.StatusError
	if errors.As(err, &refused) {
		return 0, &publishRefusedError{firstpublish.ID(doc), refused.Status, classifyError(refused.Status, refused.Body)}
	}
	if err != nil {
		return 0, fmt.Errorf("%s: %w", firstpublish.ID(doc), err)
	}
	return outcome, nil
}

// notPublishedNote says why a document was left alone.
func notPublishedNote(t firstpublish.Target, doc map[string]any, outcome firstpublish.Outcome) string {
	id := firstpublish.ID(doc)
	switch outcome {
	case firstpublish.Same:
		return id + " is already published with this content"
	case firstpublish.Kept:
		return id + " is already published with other content; left as it is"
	default:
		return fmt.Sprintf("%s is there as a draft that is not published; read and publish it with: %s", id, t.PublishCommand(doc))
	}
}
