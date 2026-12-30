package apiclient

import (
	"encoding/json"
	"errors"
	"strings"
	"unicode"
)

// MutateResults keeps the legacy contract for operations that need no
// receipt. Create and Duplicate check the returned id themselves.
func (c *Client) MutateResults(mutations []map[string]interface{}) ([]MutationResult, error) {
	receipt, err := c.mutate(mutations, false)
	if receipt == nil {
		return nil, err
	}
	return receipt.Results, nil
}

type mutationReceipt struct {
	TransactionID string           `json:"transactionId"`
	Results       []MutationResult `json:"results"`
	DryRun        bool             `json:"dryRun"`
	Error         json.RawMessage  `json:"error"`
}

// ErrSaveUnconfirmed leaves the edited values with the user for verification.
var ErrSaveUnconfirmed = errors.New("save not confirmed by the server")

// SavePatch requires the mutate controller's receipt for this document.
// Patching a published id can return the new draft's id.
func (c *Client) SavePatch(typeName, id string, fields map[string]any) error {
	patch := map[string]any{"id": id, "type": typeName, "set": fields}
	receipt, err := c.mutate([]map[string]any{{"patch": patch}}, true)
	if err != nil {
		return err
	}
	if receipt == nil || receipt.DryRun || receipt.Error != nil ||
		strings.TrimSpace(receipt.TransactionID) == "" || len(receipt.Results) != 1 {
		return ErrSaveUnconfirmed
	}
	r := receipt.Results[0]
	draft := "drafts." + strings.TrimPrefix(id, "drafts.")
	if id == "" || r.Operation != "update" || (r.ID != id && r.ID != draft) {
		return ErrSaveUnconfirmed
	}
	return nil
}

// Match encoding/json's case folding, including non-ASCII field names.
func foldReceiptRune(r rune) rune {
	for {
		next := unicode.SimpleFold(r)
		if next <= r {
			return next
		}
		r = next
	}
}

// Only the receipt and each result are protocol objects. Leave document
// and other field values opaque, even if they contain a key named results.
func uniqueSaveFields(dec *json.Decoder, receipt bool) bool {
	if start, err := dec.Token(); err != nil || start != json.Delim('{') {
		return false
	}
	seen := make(map[string]bool)
	var value json.RawMessage
	for dec.More() {
		token, err := dec.Token()
		name, ok := token.(string)
		if err != nil || !ok {
			return false
		}
		key := strings.Map(foldReceiptRune, name)
		if seen[key] {
			return false
		}
		seen[key] = true
		if receipt && strings.EqualFold(name, "results") {
			if start, err := dec.Token(); err != nil || start != json.Delim('[') {
				return false
			}
			for dec.More() {
				if !uniqueSaveFields(dec, false) {
					return false
				}
			}
			if end, err := dec.Token(); err != nil || end != json.Delim(']') {
				return false
			}
		} else if dec.Decode(&value) != nil {
			return false
		}
	}
	end, err := dec.Token()
	return err == nil && end == json.Delim('}')
}
