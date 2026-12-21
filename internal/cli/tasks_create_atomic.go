package cli

import (
	"regexp"
	"strings"

	"github.com/FRIKKern/barkpark/internal/manifest"
)

// The recovery command can name a caller-provided id even if no response
// arrives. Keep arbitrary shell expressions out of that command.
var taskBirthIDPattern = regexp.MustCompile(`^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$`)

var newTaskBirthID = func() string { return "task-" + newIdempotencyKey()[:16] }

// Mint a canonical id once so both mutations and all resends name one task.
// Draft-only creates still use the server's allocator.
func taskBirthMutations(create map[string]any, publish bool) ([]map[string]any, string) {
	batch := []map[string]any{{"create": create}}
	if !publish {
		return batch, ""
	}
	id, _ := create["_id"].(string)
	if id == "" {
		id = newTaskBirthID()
		create["_id"] = id
	}
	id = strings.TrimPrefix(id, "drafts.")
	return append(batch, map[string]any{"publish": map[string]any{"id": id, "type": "task"}}), id
}

func taskBirthResult(body []byte, id string) (taskCreateRecord, bool) {
	draft, ok := firstMutationRecord(body)
	if !ok || draft.id != "drafts."+id {
		return taskCreateRecord{}, false
	}
	live, ok := mutationRecord(body, 1)
	return live, ok && live.id == id && live.hasDraft && !live.draft
}

func publishTaskBirth(out *writer, ctx manifest.Context, batch []map[string]any, id, title, key string) int {
	status, body, headers, attempts, err := sendMutationsIdempotentFull(sendTaskMutationsFull, ctx, batch, legKey(key, "create"))
	ambiguous := func(class, detail string) int {
		return renderAmbiguousWrite(out, ambiguousWrite{class: class, leg: "create and publish", docID: id, title: title, detail: detail})
	}
	switch {
	case err != nil:
		return ambiguous(residuePublishAmbiguousTransport, err.Error())
	case committedFault(status, headers):
		return renderTaskCreated(out, "", renderCommittedPublishNote(out, id, status, body), nil)
	case status >= 500:
		return ambiguous(residuePublishAmbiguousServerFault, mutateErrorMessage(status, body))
	case status < 200 || status >= 300:
		if resendRefusedOwnKey(attempts, body) {
			return ambiguous(residuePublishResendKeyRefused, mutateErrorMessage(status, body))
		}
		if resendMayHaveLanded(attempts, status, body) {
			return ambiguous(residuePublishResendRefused, mutateErrorMessage(status, body))
		}
		return renderTaskCreateRefusal(out, "create and publish", status, body)
	}
	record, ok := taskBirthResult(body, id)
	if !ok {
		return ambiguous(residuePublishResultUnreadable, "the batch did not return the expected published task")
	}
	return renderTaskCreated(out, "", record, dedupeMutateWarnings(mutateWarnings(body)))
}
