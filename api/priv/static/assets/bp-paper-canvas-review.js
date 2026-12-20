// One review helper per Studio or reader save coordinator. The queues belong
// to the coordinator. Pass the current conflict and document key at decision
// time so a later choice cannot act on an old snapshot of either.
window.BarkparkPaperCanvasReview = ({
  identityFor, mutationQueue, mutationById, coordinator, sources, quarantinedEchoes,
}) => {
  const canvasDestination = source => {
    const data = source.dataset;
    return JSON.stringify([identityFor(source).key, data.paperContainerKind, data.paperContainerId,
      data.paperContainerRowId, data.paperContainerColumnIndex, data.paperField, data.canvasField]);
  };
  const canvasReview = (source, entry) => {
    const canvas = source?.querySelector?.("bp-paper-canvas");
    if (!canvas?.pendingInputScope) return null;
    const { seed, ids, seq } = canvas.pendingInputScope();
    const reviewed = entry?.source === source && entry.payload?.ops
      ? entry.payload.ops.map(op => op.id ?? op.block?.id).filter(Boolean) : ids;
    return { canvas, seed, seq, destination: canvasDestination(source), ids: [...new Set(reviewed)] };
  };
  const currentReview = (review, conflict, documentKey) => {
    const scope = review.canvas.pendingInputScope();
    // The timer can publish an unsent head while review is open.
    // It is still local only if this source and request own that head.
    const unsent = scope.requestId && mutationQueue.find(entry =>
      entry.source === conflict.source && !entry.attempted && entry.requestId === scope.requestId);
    return review.seed === scope.seed && (review.seq === scope.seq || (review.seq == null && unsent)) &&
      review.destination === canvasDestination(conflict.source) &&
      conflict.source.querySelector("bp-paper-canvas") === review.canvas &&
      conflict.documentKey === documentKey && { ...scope, unsent };
  };

  function bpPaperDiscardPendingSource(source, selection) {
    const editor = source?.matches?.("bp-paper-canvas, bp-paper-editor")
      ? source
      : source?.querySelector?.("bp-paper-canvas, bp-paper-editor");
    if (typeof editor?.resolveConflictWithServerBlock === "function") {
      editor.resolveConflictWithServerBlock(editor.block);
      return true;
    }
    if (selection) return editor?.resolveConflictWithServerBlocksV2?.(editor.blocks, selection) === true;
    if (typeof editor?.resolveConflictWithServerBlocks === "function") {
      editor.resolveConflictWithServerBlocks(editor.blocks);
      return true;
    }
    return false;
  }

  function acceptLatest({
    conflict, documentKey, chosenSource, latest, latestRevisionIsCurrentOrNewer, mutationActive, reloadBoundary,
  }) {
    const review = conflict?.canvasReview;
    let reviewedEntry = conflict?.entry;
    let chosenEcho;
    if (review) {
      if (!latestRevisionIsCurrentOrNewer || mutationActive || !review.ids.length) return false;
      const scope = currentReview(review, conflict, documentKey);
      if (!scope) return false;
      if (scope.unsent) {
        reviewedEntry = scope.unsent;
        // This exact request never reached the transport. Release it
        // through the same reversible preparation as a refused receipt.
        review.canvas.acknowledgeOps(scope.seq, false);
      }
      const selection = { token: scope.token, discardIds: review.ids };
      chosenEcho = latest.findLast(echo => echo.source === chosenSource);
      // Prepare and install before releasing either FIFO. The canvas can
      // enqueue a new batch synchronously while the refused head is pinned.
      const installed = reloadBoundary
        ? bpPaperDiscardPendingSource(chosenSource, selection)
        : chosenEcho ? chosenEcho.apply("external-resync", selection)
        : reviewedEntry?.conflictBlocks &&
          review.canvas.resolveConflictWithServerBlocksV2(reviewedEntry.conflictBlocks, selection);
      if (!installed) return false;
    }
    for (let index = mutationQueue.length - 1; index >= 0; index--) {
      const entry = mutationQueue[index];
      if (entry.source !== chosenSource || (review && entry !== reviewedEntry)) continue;
      mutationQueue.splice(index, 1);
      mutationById.delete(entry.requestId);
      coordinator._notifyResult(entry, false, { discarded: true });
      coordinator._resolveWaiters(entry, false);
    }
    if (reloadBoundary && !review) bpPaperDiscardPendingSource(chosenSource);
    if (!review?.canvas.hasPendingChanges()) sources.delete(chosenSource);
    return { review, chosenEcho };
  }

  function reviewReload(reloadBoundary, retainedReloadReply, retainedDocumentKey, latestRevision) {
    const nextReloadSource = reloadBoundary && coordinator.firstUnsavedWithin(reloadBoundary);
    if (nextReloadSource) {
      coordinator._setConflict(
        {
          ...retainedReloadReply,
          current_rev: latestRevision,
          fallback_unsafe: true,
          reload_on_latest: true,
        },
        nextReloadSource,
        retainedDocumentKey,
      );
      return false;
    }
    const nextReloadEcho = reloadBoundary && quarantinedEchoes.findLast((echo) => {
      if (!echo.reloadOnLatest ||
          (echo.documentKey && echo.documentKey !== retainedDocumentKey)) return false;
      const boundary = echo.source?.closest?.("[data-paper-terminal-boundary]");
      return boundary && boundary !== reloadBoundary &&
        coordinator.firstUnsavedWithin(boundary);
    });
    if (nextReloadEcho) {
      const boundary = nextReloadEcho.source.closest("[data-paper-terminal-boundary]");
      coordinator._setConflict(
        {
          current_rev: nextReloadEcho.rev,
          fallback_unsafe: true,
          reload_on_latest: true,
        },
        coordinator.firstUnsavedWithin(boundary),
        nextReloadEcho.documentKey || retainedDocumentKey,
      );
      return false;
    }
    return true;
  }

  function resync(latest, chosenSource, chosenEcho, review) {
    let replacedChosenSource = Boolean(review);
    latest.forEach((echo) => {
      if (typeof echo.apply !== "function" || echo === chosenEcho) return;
      if (echo.source !== chosenSource) {
        echo.apply("external");
        return;
      }
      if (!review && echo.apply("external-resync") !== false) {
        replacedChosenSource = true;
      }
    });
    return replacedChosenSource;
  }

  return { canvasReview, currentReview, acceptLatest, reviewReload, resync };
};
