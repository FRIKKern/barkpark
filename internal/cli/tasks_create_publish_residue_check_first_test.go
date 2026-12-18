package cli

// When the publish MAY have landed, the residue must not call the row a draft
// only, and must not offer `bp doc delete` before the person has looked
// (#26844 review, rev26733). `bp doc delete task <id>` deletes the PUBLISHED
// task too (Content.delete_document), so "DRAFT ONLY … OR delete it" after a
// publish that landed is a way to lose a real task.

import (
	"bytes"

	"strings"
	"testing"
)

// checkFirst asserts the residue text never claims DRAFT ONLY and never offers
// the delete before the `bp task get` check.
func checkFirst(t *testing.T, label, text, bareID string) {
	t.Helper()
	if strings.Contains(text, "DRAFT ONLY") {
		t.Errorf("%s: claims DRAFT ONLY though the publish may have landed:\n%s", label, text)
	}
	get := strings.Index(text, "bp task get "+bareID)
	if get < 0 {
		t.Errorf("%s: does not say to check with bp task get %s first:\n%s", label, bareID, text)
	}
	if del := strings.Index(text, "bp doc delete"); del >= 0 && (get < 0 || del < get) {
		t.Errorf("%s: offers bp doc delete before the check:\n%s", label, text)
	}
}

func TestMaybePublishedResidueChecksBeforeOfferingDelete(t *testing.T) {
	for _, class := range []string{
		residuePublishAmbiguousTransport,
		residuePublishAmbiguousServerFault,
		residuePublishResultUnreadable,
		residuePublishResendKeyRefused,
		residuePublishResendRefused,
	} {
		var so, se bytes.Buffer
		renderAmbiguousWrite(&writer{stdout: &so, stderr: &se}, ambiguousWrite{class: class, docID: "task-970"})
		checkFirst(t, class, se.String(), "task-970")
	}
}

func TestMaybePublishedResidueEndToEnd(t *testing.T) {
	_, _, stderr, _ := runScriptedPublish(t, [2]string{"500", fault500}, [2]string{"422", keyReused422})
	checkFirst(t, "publish 500 then 422", stderr, "task-950")
}

const notFound404 = `{"error":{"code":"not_found","message":"document not found"}}`

// #26844 review round 3: attempt 1 committed (the publish removed the draft)
// and answered 500, so the resend's publish answered not_found. A 4xx on a
// RESEND is not a definite refusal: an earlier attempt may have published. On
// 4387843e60 this discarded, then printed DRAFT ONLY and offered the delete.
func TestTaskCreatePublishNotFoundOnAResendKeepsTheDraftAndChecksFirst(t *testing.T) {
	code, so, se, kinds := runScriptedPublish(t, [2]string{"500", fault500}, [2]string{"404", notFound404})
	for _, k := range kinds {
		if k == "discardDraft" {
			t.Fatalf("discardDraft was sent after a resend's 4xx; an earlier attempt may have published: %v", kinds)
		}
	}
	if code != exitAmbiguous {
		t.Fatalf("exit = %d, want exitAmbiguous (%d)\nstdout=%s\nstderr=%s", code, exitAmbiguous, so, se)
	}
	checkFirst(t, "publish 500 then 404", se, "task-950")
}

func TestTaskCreatePublishNotFoundOnFirstSendRollsBack(t *testing.T) {
	code, _, _, kinds := runScriptedPublish(t, [2]string{"404", notFound404})
	if code != exitGeneric || len(kinds) != 1 {
		t.Fatalf("expected one refused batch, got %d %v", code, kinds)
	}
}
