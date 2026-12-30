(function () {
  "use strict";

  window.BarkparkDeskTasks = {
    mounted: function () {
      var hook = this;
      this.handleEvent("desk:focus-done", function (event) {
        hook.focusDone(event.id);
      });
    },
    beforeUpdate: function () {
      if (this.el.ownerDocument.activeElement !== this.target) this.target = null;
    },
    updated: function () {
      // Another save can replace the end message with Show more, or move
      // the focused task again. Only recover focus lost in this patch.
      var doc = this.el.ownerDocument;
      if (this.target && doc.activeElement === doc.body) this.focusDone(this.target.id);
    },
    focusDone: function (id) {
      var target = this.el.ownerDocument.getElementById(id);
      if (!target || !this.el.contains(target) || !target.getClientRects().length) {
        target = this.el.querySelector('[phx-click="more-done"]');
        if (!target || !target.getClientRects().length) {
          target = this.el.querySelector('[role="tab"][aria-selected="true"]');
        }
      }
      this.target = target;
      if (target) target.focus();
    }
  };
})();
