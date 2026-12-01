package apiclient

// ListenRefusedError is the non-200 reply that ends Listen: the initial
// connect, a mid-life 4xx, or a 5xx past the reconnect cap. It keeps the HTTP
// status and body so `bp listen` can pick its exit code from the error table
// (docs/cli/error-exit-table.md) instead of one blanket exit 1. Error() is the
// same text humanAPIError always printed, so stderr does not change.
type ListenRefusedError struct {
	Status int
	Body   []byte
}

func (e *ListenRefusedError) Error() string {
	return humanAPIError(e.Status, e.Body).Error()
}
