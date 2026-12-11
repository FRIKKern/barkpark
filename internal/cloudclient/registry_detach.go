package cloudclient

import "context"

// DetachRegistryOnly removes the Cloud registry entry through the operator
// endpoint. A dedicated path never falls back to ordinary deprovisioning.
func (c *Client) DetachRegistryOnly(ctx context.Context, id string, forceLive bool) error {
	path := "/v1/operator/barkparks/" + esc(id) + "/registry"
	if forceLive {
		path += "?force_live=true"
	}
	status, body, err := c.do(ctx, "DELETE", path, true, nil)
	if err != nil {
		return err
	}
	if !ok(status) {
		return routeError(status, body)
	}
	return nil
}
