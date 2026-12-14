.PHONY: deploy rebuild restart status logs seed seed-check setup dev update doctor reap-test-dbs test clean tui api domain-cutover precheck web web-build hooks format format-check cli-build cli-install cli-release cli-checksums cli-assets-sync cli-assets-check provisioner-catalog-sync cloud-preview cloud-shots cloud-format-check wasm wasm-siblings-check

# No default host: the old prod box (barkpark-cms) was deleted on 2026-10-03.
# `make domain-cutover` needs SSH_HOST=root@<box> on its command line.
SSH_HOST ?=
PROD_APP_DIR ?= /opt/barkpark

# `make deploy`'s own post-rebuild liveness poll. Defaults are the prod values;
# scripts/deploy-receipt-failure.test.sh shrinks them so the refusal arm is
# provable offline in ~0s.
BP_DEPLOY_POLL_ATTEMPTS ?= 20
BP_DEPLOY_POLL_SLEEP ?= 2

# ── Server operations (run on Hetzner VPS) ───────────────────────────────────

rebuild: ## Rebuild Phoenix + TUI after code changes, restart service
	@# Delegates to the ONE build-aside-and-swap engine shared with the
	@# post-merge hook and the self-update endpoint (its repo-local flock
	@# serializes concurrent builders over the shared api/_build_next).
	@# Exit 1 = build failed, old build untouched, no restart.
	bash scripts/deploy-rebuild.sh
	@echo ">> Done. Check: make status"

restart: ## Restart the Phoenix service
	sudo systemctl restart barkpark

stop: ## Stop the Phoenix service
	sudo systemctl stop barkpark

status: ## Show service status
	@systemctl status barkpark --no-pager || true

logs: ## Tail Phoenix service logs
	@journalctl -u barkpark -f --no-pager

seed: ## Re-seed the database
	cd api && bash start.sh mix run priv/repo/seeds.exs

seed-check: ## Audit the served scaffy catalog vs the main corpus (tokenless drift tripwire)
	@# Tokenless: reads the PUBLISHED perspective with a plain GET — no creds.
	@# Exits nonzero on ANY drift OR on a fetch failure (a check that cannot
	@# check must never report clean). Remediation: re-seed per
	@# scaffy/seed/README.md, or let the ACTING gate in
	@# .github/workflows/scaffy-catalog-drift.yml auto-seed it (charter D100;
	@# secret-gated — reds hard until BARKPARK_SEED_TOKEN is minted).
	go run ./scaffy/seed --check

migrate: ## Run database migrations
	cd api && bash start.sh mix ecto.migrate

reset-db: ## Drop, recreate, migrate, and seed the database
	cd api && bash start.sh mix ecto.reset

# ── Local development ────────────────────────────────────────────────────────

dev: wasm ## Start tmux dev session (CC + TUI + Phoenix)
	./scripts/dev/dev.sh

update: ## LOCAL: pull + rebuild bp + deps + migrations + digest of what changed
	@bash scripts/local-update.sh

doctor: ## LOCAL: read-only staleness report (behind? bp stale? migrations pending?)
	@bash scripts/doctor.sh

reap-test-dbs: ## LOCAL: preview orphaned barkpark_test* databases (DRY RUN; add APPLY=1 to drop)
	@bash scripts/reap-test-databases.sh $(if $(APPLY),--apply,) $(if $(HOURS),--older-than-hours $(HOURS),)

test: ## LOCAL: run the API test suite; drops this lane's MIX_TEST_PARTITION db afterward (backstop: make reap-test-dbs)
	@MIX_TEST_PARTITION="$(MIX_TEST_PARTITION)" bash scripts/test-partition-cleanup.sh $(ARGS)

api: ## Start Phoenix API locally (dev mode)
	cd api && mix phx.server

tui: ## Build and run the Go TUI locally
	go run ./cmd/barkpark

web: ## Start the Next.js Vercel demo (web/) locally on :3000
	cd web && pnpm dev

web-build: ## Build the Next.js Vercel demo (web/) for production
	cd web && pnpm build

run: ## Start Phoenix (if needed) and run TUI
	./scripts/dev/run.sh

build: ## Build Go TUI binary
	@# bin/barkpark is the TRACKED personal-local launcher script — the compiled
	@# TUI must NOT share its name (go build refuses to overwrite a non-binary).
	go build -o bin/barkpark-tui ./cmd/barkpark

clean: ## Remove build artifacts
	rm -f bin/barkpark-tui
	rm -rf tmp/
	cd api && rm -rf _build/

# ── bp CLI release (M4 GA) ───────────────────────────────────────────────────
# Cross-compile the single `bp` binary (root package main: CLI + TUI) for the
# four supported targets into dist/. dist/ is gitignored — these are build
# artifacts consumed by scripts/install-cli.sh (curl|sh installer) and the
# cli-release.yml workflow (cli-v* tags).
# -s -w strips symbol tables + DWARF; -trimpath strips builder paths from
# panics; CGO_ENABLED=0 keeps cross-compiles static (dep tree is pure Go).
# VERSION/COMMIT/DATE are injected into internal/cli via -ldflags -X — plain
# `go build` stays "dev".

VERSION ?= dev
COMMIT  ?= $(shell git rev-parse --short HEAD 2>/dev/null || echo unknown)
DATE    ?= $(shell date -u +%Y-%m-%dT%H:%M:%SZ)
MODULE  := github.com/FRIKKern/barkpark
GOFLAGS_RELEASE := -trimpath
LDFLAGS := -s -w \
  -X $(MODULE)/internal/cli.cliVersion=$(VERSION) \
  -X $(MODULE)/internal/cli.cliCommit=$(COMMIT) \
  -X $(MODULE)/internal/cli.cliDate=$(DATE)
CLI_TARGETS := bp-darwin-arm64 bp-darwin-amd64 bp-linux-arm64 bp-linux-amd64 bp-windows-amd64.exe bp-windows-arm64.exe

# deploy.sh is go:embedded into bp (internal/cli/setup/assets/) so a
# curl-installed binary can deploy without a checkout. The canonical script
# stays at the repo root; sync copies it in before every build, and check is
# the CI drift guard (cli-release.yml runs it against the committed asset).
cli-assets-sync: ## Sync deploy.sh, entra-app-register.sh and deploy/azure into the go:embed assets (internal/cli/setup/assets/)
	cp deploy.sh internal/cli/setup/assets/deploy.sh
	cp scripts/entra-app-register.sh internal/cli/setup/assets/entra-app-register.sh
	rm -rf internal/cli/setup/assets/azure
	mkdir -p internal/cli/setup/assets/azure
	cp -R deploy/azure/. internal/cli/setup/assets/azure/

cli-assets-check: ## Fail when an embedded asset drifted from the repo copy
	cmp deploy.sh internal/cli/setup/assets/deploy.sh
	cmp scripts/entra-app-register.sh internal/cli/setup/assets/entra-app-register.sh
	diff -r deploy/azure internal/cli/setup/assets/azure

# The deploy templates (templates/<name>/) are go:embedded into the provisioner
# (internal/provisioner/catalog/templates/) for the dwb-4 content bootstrap.
# The canonical files stay at the repo root; sync MIRRORS the manifest +
# schemas + seed of every templates/<name>/ that carries a
# barkpark.template.json (the list is derived, never hand-maintained — a new
# template is picked up by its manifest alone, and a removed one is pruned by
# the rm -rf), and TestEmbeddedCatalogMatchesRepoRoot is the per-test-run
# drift guard in both directions.
provisioner-catalog-sync: ## Mirror deploy templates into the provisioner's go:embed catalog
	@rm -rf internal/provisioner/catalog/templates
	@for m in templates/*/barkpark.template.json; do \
	  t=$$(basename $$(dirname $$m)); \
	  mkdir -p internal/provisioner/catalog/templates/$$t/schemas; \
	  cp templates/$$t/barkpark.template.json internal/provisioner/catalog/templates/$$t/; \
	  cp templates/$$t/schemas/*.json internal/provisioner/catalog/templates/$$t/schemas/; \
	  cp templates/$$t/seed*.json internal/provisioner/catalog/templates/$$t/ 2>/dev/null || true; \
	done
	@echo ">> provisioner catalog synced"

# The DEPLOYABLE app trees (js/packages/create-barkpark-app/templates/<slug>/)
# are vendored into the control plane (cloud/priv/templates/) so the gh-3
# "Create GitHub repo" flow can push a template's Next.js app into the user's
# repo — cloud/Dockerfile COPYs only lib/ priv/ config/, so the js/ source is
# NOT reachable at run time. The canonical files stay under create-barkpark-app;
# sync re-copies each app tree byte-for-byte, and
# BarkparkCloud.Templates.AppFilesDriftTest is the per-test-run drift guard.
# ONE implementation, not two: this target delegates to
# scripts/sync-starter-templates.mjs, which also COMPOSES templates/_shared/
# under each starter exactly as create-barkpark-app's scaffold() does. A
# hand-rolled `cp` loop here would mirror the starter dir alone and drop the 16
# shared files, so the mirror must go through the same composer.
# Only templates that ship a deployable app (create-barkpark-app AVAILABLE_TEMPLATES
# = website-starter, blog-starter) are vendored — place-directory has no app tree.
cloud-templates-sync: ## Vendor the deployable app trees into the control plane (cloud/priv/templates)
	@node scripts/sync-starter-templates.mjs
	@echo ">> control-plane app templates synced"

# ── Cloud SPA preview harness (charter D63 — "LOOK AT IT") ────────────────────
# Render any committed screen state of the Cloud dashboard with no backend, so
# painful-to-reach states (mid-provision, failed, suspended, logged-out) are one
# command away. Fixtures + docs: cloud/priv/static/__preview__/ (serve.mjs head).
cloud-preview: ## Serve the Cloud SPA preview (scenarios via ?scen=, e.g. ?scen=mixed-fleet)
	node cloud/priv/static/__preview__/serve.mjs

cloud-shots: ## Headless-Chrome screenshots of every preview scenario (light+dark, 2 widths)
	bash cloud/priv/static/__preview__/shoot.sh

cli-build: cli-assets-sync ## Build native bp binary into dist/ (this host's GOOS/GOARCH)
	@echo ">> Building native bp $(VERSION) -> dist/bp..."
	CGO_ENABLED=0 go build $(GOFLAGS_RELEASE) -ldflags "$(LDFLAGS)" -o dist/bp ./cmd/barkpark
	@echo ">> Done: dist/bp"

# Where the installed `bp` lands on PATH. Default mirrors doctor.sh's hint and
# the common `~/.local/bin` user-bin dir; override for a different prefix,
# e.g. `make cli-install BINDIR=/usr/local/bin`.
BINDIR ?= $(HOME)/.local/bin

cli-install: cli-build ## LOCAL: build + install the STAMPED bp onto PATH ($(BINDIR)/bp)
	@# cli-build stamps cliCommit/cliVersion/cliDate via -ldflags; install (not a
	@# bare `go build`) PRESERVES that stamp so `make doctor` can prove provenance.
	@mkdir -p "$(BINDIR)"
	@install -m 0755 dist/bp "$(BINDIR)/bp"
	@echo ">> Installed stamped bp -> $(BINDIR)/bp"
	@# Fail loudly if the copy we just placed lacks a commit stamp — an unstamped
	@# binary is exactly the drift doctor.sh reds on, so never call it installed.
	@"$(BINDIR)/bp" version -o json 2>/dev/null | grep -q '"commit"' \
	  || { echo "!! installed bp has NO commit stamp (built without -ldflags) — provenance broken"; exit 1; }
	@echo ">> Provenance OK: $$("$(BINDIR)/bp" version -o json 2>/dev/null)"
	@command -v bp >/dev/null 2>&1 && [ "$$(command -v bp)" != "$(BINDIR)/bp" ] \
	  && echo ">> NOTE: PATH resolves bp to $$(command -v bp), not $(BINDIR)/bp — adjust PATH or BINDIR" || true

# THE SHARED BINARY HAS NO UNDO, and that is why a stale fleet bp stays stale.
# `$(BINDIR)/bp` is ONE file that every concurrent agent session on this host
# executes for `bp task claim|pulse|stamp|close`. `cli-install` overwrites it in
# place: `install -m 0755` truncates the target, so the moment it runs the
# previous binary NO LONGER EXISTS ANYWHERE, and a swap that turns out to be
# wrong can only be undone by rebuilding from the old commit — which needs that
# commit, which is exactly what the overwritten binary was carrying. The swap
# everybody is afraid of is not afraid of the BUILD; it is afraid of the
# missing undo. This target adds it: the outgoing binary is copied to
# `$(BINDIR)/bp.prev-<its own stamped commit>` BEFORE anything replaces it, and
# the one-line restore is printed at the end where the operator can copy it.
#
# The backup is keyed on the OUTGOING commit, never on a date or a serial: two
# runs from the same old binary write the same path (idempotent), and two runs
# from different ones cannot clobber each other's undo.
cli-install-safe: cli-build ## LOCAL: back up the installed bp, THEN install (prints the one-line rollback)
	@mkdir -p "$(BINDIR)"
	@rm -f "$(BINDIR)/.bp.prev-commit"
	@if [ -e "$(BINDIR)/bp" ]; then prev="$$("$(BINDIR)/bp" version -o json 2>/dev/null | sed -n 's/.*"commit":"\([^"]*\)".*/\1/p')"; [ -n "$$prev" ] || prev=unstamped; cp -p "$(BINDIR)/bp" "$(BINDIR)/bp.prev-$$prev" || exit 1; printf '%s\n' "$$prev" > "$(BINDIR)/.bp.prev-commit"; echo ">> Backed up the outgoing bp ($$prev) -> $(BINDIR)/bp.prev-$$prev"; else echo ">> No existing $(BINDIR)/bp to back up (first install)"; fi
	@$(MAKE) --no-print-directory cli-install
	@prev="$$(cat "$(BINDIR)/.bp.prev-commit" 2>/dev/null)"; if [ -n "$$prev" ]; then echo ">> ROLLBACK (one line): cp -p $(BINDIR)/bp.prev-$$prev $(BINDIR)/bp"; fi


# The pdrender→TUI wasm the paper reader lazy-loads (api/.../bulldocs.html.heex
# fetches /assets/bp-pdrender.wasm.gz). Built from #1357's entry (cmd/pdrender-wasm)
# with a PINNED toolchain: Go's js/wasm output is not byte-reproducible across
# toolchain versions, and the committed bp-wasm-exec.js loader is version-matched,
# so we pin rather than diff. The loader (bp-wasm-exec.js) is committed + host-stable
# text — NOT rebuilt here. Regenerated at dev (make dev prereq) and at deploy
# (scripts/deploy-rebuild.sh); the CI gate builds + smokes it.
# BOTH SIBLINGS, ALWAYS. Plug.Static runs with `gzip: true`, which makes the
# IDENTITY url `/assets/bp-pdrender.wasm` a real, advertised route: a client that
# sends `Accept-Encoding: gzip` gets the `.gz` bytes under that url, and a client
# that sends `Accept-Encoding: identity` gets... 404, because for years this
# target emitted the `.gz` and nothing else. Same url, two answers, decided by a
# request header — a static plug 404ing a file it advertises (het-bl-wasm-identity-404;
# live-proven on guerrilla, c318eed604:tooling/grip/ledger/het-w1-s3-residuals-2026-08-08.md e2).
# So the build now writes the uncompressed blob to its own path FIRST and gzips
# FROM that exact file, which also makes the two siblings byte-identical by
# construction rather than by coincidence. Neither is committed (see .gitignore).
# GUARDED BY: .github/workflows/pdrender-wasm.yml — its `paths:` filter lists
# `Makefile`, so editing the targets below fires `make wasm` + the node smoke in
# CI. Before task-519d5ea68ddca27f it did not, and this recipe was unguarded.
WASM_GO_VERSION ?= 1.26.8

WASM_IDENTITY := api/priv/static/assets/bp-pdrender.wasm
WASM_GZ       := api/priv/static/assets/bp-pdrender.wasm.gz

wasm: ## Build the pdrender→TUI wasm the paper reader lazy-loads (GOOS=js, pinned toolchain)
	@echo ">> Building pdrender wasm (go$(WASM_GO_VERSION), js/wasm) -> $(WASM_IDENTITY) + $(WASM_GZ)..."
	@command -v gzip >/dev/null 2>&1 || { echo "!! gzip not found on PATH"; exit 1; }
	@test -f api/priv/static/assets/bp-wasm-exec.js || { echo "!! api/priv/static/assets/bp-wasm-exec.js (committed loader) missing"; exit 1; }
	@# Write the identity blob to its FINAL path first, then gzip FROM it. Building
	@# to a temp dir and compressing that would leave the two siblings related only
	@# by a convention nobody checks; this way the `.gz` is literally the served
	@# `.wasm` compressed, and wasm-siblings-check below proves it every build.
	GOTOOLCHAIN=go$(WASM_GO_VERSION) GOOS=js GOARCH=wasm go build -trimpath -ldflags=-buildid= -o $(WASM_IDENTITY) ./cmd/pdrender-wasm
	gzip -9 -c $(WASM_IDENTITY) > $(WASM_GZ)
	@$(MAKE) --no-print-directory wasm-siblings-check
	@echo ">> Done: $(WASM_IDENTITY) ($$(ls -lh $(WASM_IDENTITY) | awk '{print $$5}')) + $(WASM_GZ) ($$(ls -lh $(WASM_GZ) | awk '{print $$5}'))"

wasm-siblings-check: ## Assert BOTH pdrender wasm siblings exist and the .gz is exactly the .wasm compressed
	@# The arm for het-bl-wasm-identity-404. It is a SEPARATE target, not inlined in
	@# the recipe above, so that deleting the identity emission from `wasm` — the
	@# original defect — reds this check instead of silently taking the old path.
	@# Three ways to fail, all of them real: no identity sibling (the 404 returns),
	@# no gz sibling (the reader's own fetch 404s), or the two disagree (Plug.Static
	@# would then serve DIFFERENT bytes to gzip and identity clients under one url).
	@test -s $(WASM_IDENTITY) || { echo "!! MISSING $(WASM_IDENTITY) — /assets/bp-pdrender.wasm 404s for Accept-Encoding: identity (het-bl-wasm-identity-404)"; exit 1; }
	@test -s $(WASM_GZ) || { echo "!! MISSING $(WASM_GZ) — the paper reader fetches this path directly"; exit 1; }
	@gzip -dc $(WASM_GZ) | cmp -s - $(WASM_IDENTITY) || { echo "!! $(WASM_GZ) is NOT $(WASM_IDENTITY) compressed — one url, two different payloads by Accept-Encoding"; exit 1; }
	@echo ">> wasm siblings OK: $(WASM_IDENTITY) == gunzip($(WASM_GZ))"

cli-release: cli-assets-sync ## Cross-compile bp for darwin/linux/windows × arm64/amd64 into dist/
	@echo ">> Cross-compiling bp $(VERSION) for 6 targets into dist/..."
	CGO_ENABLED=0 GOOS=darwin  GOARCH=arm64 go build $(GOFLAGS_RELEASE) -ldflags "$(LDFLAGS)" -o dist/bp-darwin-arm64 ./cmd/barkpark
	CGO_ENABLED=0 GOOS=darwin  GOARCH=amd64 go build $(GOFLAGS_RELEASE) -ldflags "$(LDFLAGS)" -o dist/bp-darwin-amd64 ./cmd/barkpark
	CGO_ENABLED=0 GOOS=linux   GOARCH=arm64 go build $(GOFLAGS_RELEASE) -ldflags "$(LDFLAGS)" -o dist/bp-linux-arm64 ./cmd/barkpark
	CGO_ENABLED=0 GOOS=linux   GOARCH=amd64 go build $(GOFLAGS_RELEASE) -ldflags "$(LDFLAGS)" -o dist/bp-linux-amd64 ./cmd/barkpark
	CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build $(GOFLAGS_RELEASE) -ldflags "$(LDFLAGS)" -o dist/bp-windows-amd64.exe ./cmd/barkpark
	CGO_ENABLED=0 GOOS=windows GOARCH=arm64 go build $(GOFLAGS_RELEASE) -ldflags "$(LDFLAGS)" -o dist/bp-windows-arm64.exe ./cmd/barkpark
	@echo ">> Done. Artifacts:"
	@ls -lh dist/bp-*

cli-checksums: ## Write dist/checksums.txt (sha256 of the 4 release binaries)
	@echo ">> Writing dist/checksums.txt..."
	cd dist && { command -v sha256sum >/dev/null 2>&1 && sha256sum $(CLI_TARGETS) || shasum -a 256 $(CLI_TARGETS); } > checksums.txt
	@cat dist/checksums.txt

# ── Docker (alternative to native) ──────────────────────────────────────────

docker-build: ## Build Docker containers
	docker compose build

docker-up: ## Start Docker containers
	docker compose up -d

docker-down: ## Stop Docker containers
	docker compose down

docker-logs: ## Tail Docker logs
	docker compose logs -f

deploy: ## Deploy: pull main — the .githooks/post-merge hook does the clean rebuild + restart
	@# The deploy is the `.githooks/post-merge` hook (core.hooksPath=.githooks): it
	@# delegates to scripts/deploy-rebuild.sh, which builds ASIDE in api/_build_next,
	@# swaps into api/_build/prod only on success, restarts the service, then rebuilds
	@# the Go TUI. A failed build leaves the old build serving AND the hook still
	@# exits 0 — so read its output for `WARN: deploy-rebuild failed` rather than
	@# trusting the exit code. So `git pull` IS the deploy. This recipe used to
	@# DUPLICATE that (a second rm+compile+restart) — and broke when run via
	@# non-interactive ssh because `mix` is off the PATH, deleting _build/prod then
	@# failing → a from-scratch restart-recompile = prod downtime. Now we delegate.
	@#
	@# First discard build-artifact modifications that would block the pull: the hook's
	@# `go mod tidy` retidies go.sum, and older hooks built the TUI over the TRACKED
	@# bin/barkpark launcher script (fixed — the TUI now builds to bin/barkpark-tui —
	@# but a server that clobbered it before the fix still needs the restore). The
	@# hook regenerates go.sum, so discarding the server-local versions is safe.
	@#
	@# THE RECEIPT DESCENDS FROM THE HOOK'S OWN OUTCOME RECORD, not from hope.
	@# `git pull` exits 0 whatever the hook does, so this recipe used to assert
	@# "cleaned _build/prod, recompiled, and restarted" over three states it had
	@# never observed — and printed BYTE-IDENTICALLY when the hook no-opped on a
	@# laptop, when the rebuild failed, and when everything worked. The hook now
	@# writes one word to $$(git rev-parse --git-dir)/barkpark-deploy-outcome; we
	@# delete it FIRST so "missing" can only mean "the hook did not run", and every
	@# outcome gets its own receipt and its own exit code. `@sleep 8` + a
	@# `|| echo ">> Warming up"` curl is gone: that curl was TAKEN, FAILED, and
	@# laundered into a reassurance.
	@#
	@# THE POLL BELOW PROBES /status.json, NOT /api/schemas. That legacy route is
	@# mounted through BarkparkWeb.Plugs.LegacyDeprecation and carries a published
	@# `sunset: Wed, 31 Dec 2026 23:59:59 GMT`. This poll gates on the STATUS CODE
	@# and `exit 1`s when it is not 200, so on removal day a perfectly healthy box
	@# would fail EVERY deploy closed. /status.json (router.ex
	@# `get "/status.json", StatusController, :show_json`, :api pipeline only, no
	@# deprecation scope, no token) has no removal date and is a strictly stronger
	@# signal: Status.health/0 runs a bare Repo.all/1, so a dead DB is a 500.
	-@git checkout -- bin/barkpark bin/barkpark-pg go.sum 2>/dev/null
	@rm -f "$$(git rev-parse --git-dir 2>/dev/null || echo .git)/barkpark-deploy-outcome"
	git pull
	@set -e; \
	outfile="$$(git rev-parse --git-dir 2>/dev/null || echo .git)/barkpark-deploy-outcome"; \
	if [ ! -f "$$outfile" ]; then \
	  echo ">> Pulled, but the post-merge hook recorded NO outcome — it never ran (is core.hooksPath=.githooks? run: make hooks). NOTHING was cleaned, recompiled or restarted."; \
	  exit 1; \
	fi; \
	outcome="$$(cat "$$outfile" 2>/dev/null | head -1)"; \
	case "$$outcome" in \
	  rebuilt) ;; \
	  unverified) \
	    echo ">> Pulled and REBUILT, but the deploy is NOT VERIFIED — systemd accepted the restart and the app never answered 200. The new build IS installed; it is not known to be serving. Check: make logs"; \
	    exit 1 ;; \
	  failed:*) \
	    echo ">> Pulled, but the post-merge REBUILD FAILED ($${outcome#failed:}) — api/_build/prod is untouched and the OLD build is still serving. Nothing was restarted. Re-run: make rebuild"; \
	    exit 1 ;; \
	  skipped:*) \
	    echo ">> Pulled. NO rebuild was attempted here — the post-merge hook skipped it ($${outcome#skipped:}). Nothing was cleaned, recompiled or restarted. For a local refresh run: make update"; \
	    exit 1 ;; \
	  *) \
	    echo ">> Pulled, but the outcome record is unreadable ('$$outcome'). Refusing to claim a deploy."; \
	    exit 1 ;; \
	esac; \
	echo ">> Pulled. The post-merge hook rebuilt aside in api/_build_next, swapped it into api/_build/prod and restarted (recorded outcome: $$outcome)."; \
	code=000; i=0; \
	while [ "$$i" -lt "$(BP_DEPLOY_POLL_ATTEMPTS)" ]; do \
	  code="$$(bash -c '. scripts/lib/bp-curl.sh; bp_curl_code -s -o /dev/null --max-time 5 http://localhost:4000/status.json' 2>/dev/null || echo 000)"; \
	  if [ "$$code" = "200" ]; then break; fi; \
	  i=$$((i + 1)); \
	  sleep "$(BP_DEPLOY_POLL_SLEEP)"; \
	done; \
	if [ "$$code" = "200" ]; then \
	  echo ">> API is live (/status.json -> HTTP 200)."; \
	else \
	  echo ">> DEPLOY UNVERIFIED — the rebuild reported success but http://localhost:4000/status.json never answered 200 in $(BP_DEPLOY_POLL_ATTEMPTS) attempts (last: '$$code'). Check: make logs"; \
	  exit 1; \
	fi

# ── Domain cutover (prod env-only change, no code redeploy) ──────────────────
# Safely update PHX_HOST/PHX_SCHEME on the running prod server and restart.
# Does NOT rebuild or redeploy code. Does NOT touch Caddy, DNS, or secrets.
# See docs/ops/studio-nav-bug-2026-04-19.md for why this exists (task #11).

domain-cutover: ## Update prod PHX_HOST=<DOMAIN> + PHX_SCHEME=https, restart, verify
	@if [ -z "$(DOMAIN)" ]; then \
	  echo "ERROR: DOMAIN is required."; \
	  echo "  Usage: make domain-cutover DOMAIN=<domain> SSH_HOST=root@<box>"; \
	  echo "  See docs/ops/studio-nav-bug-2026-04-19.md (task #11)."; \
	  exit 2; \
	fi
	@if [ -z "$(SSH_HOST)" ]; then \
	  echo "ERROR: SSH_HOST is required (no default since the old prod box was deleted)."; \
	  echo "  Usage: make domain-cutover DOMAIN=<domain> SSH_HOST=root@<box>"; \
	  exit 2; \
	fi
	@echo ">> Updating $(SSH_HOST):$(PROD_APP_DIR)/.env — PHX_HOST=$(DOMAIN) PHX_SCHEME=https"
	ssh $(SSH_HOST) 'cd $(PROD_APP_DIR) && cp .env .env.bak.$$(date +%s) && sed -i "s|^PHX_HOST=.*|PHX_HOST=$(DOMAIN)|" .env && { grep -q "^PHX_SCHEME=" .env || echo "PHX_SCHEME=https" >> .env; }'
	@echo ">> Restarting barkpark.service"
	ssh $(SSH_HOST) 'systemctl restart barkpark.service && sleep 3 && systemctl is-active barkpark.service'
	@echo ">> Last 20 log lines"
	ssh $(SSH_HOST) 'journalctl -u barkpark -n 20 --no-pager'
	@echo ">> Verify Studio HTTP (expect 200)"
	curl -sIL https://$(DOMAIN)/studio/production | head -8
	@echo ">> Verify WebSocket (must NOT be 403)"
	curl -sI -H 'Origin: https://$(DOMAIN)' -H 'Upgrade: websocket' -H 'Connection: Upgrade' -H 'Sec-WebSocket-Key: test' -H 'Sec-WebSocket-Version: 13' https://$(DOMAIN)/live/websocket | head -5

# ── Pre-merge gate ───────────────────────────────────────────────────────────
# Mirrors .github/workflows/elixir.yml `mix-prod-compile`. Run before pushing.
# See docs/ops/merge-gates.md for the full rationale (PR #42 lessons-learned).

# Builds ASIDE in a fresh per-run api/_build_precheck.XXXXXX (mktemp), removed
# on exit (pass, fail, Ctrl-C or TERM), so concurrent prechecks never share a
# root. api/_build/prod is the LIVE build on the prod box and precheck never
# touches it, so it is safe to run anywhere. An inherited MIX_BUILD_PATH would
# override MIX_BUILD_ROOT, so it is unset first.
# Guarded by api/test/barkpark/precheck_build_aside_test.exs.
precheck: ## Run the prod-compile merge gate locally (mirrors CI; builds aside, never touches _build/prod)
	@echo ">> Pre-merge gate: clean prod build + warnings-as-errors compile (aside in api/_build_precheck.*)"
	cd api && unset MIX_BUILD_PATH && d=$$(mktemp -d _build_precheck.XXXXXX) && \
	  trap 'rm -rf "$$d"' EXIT && trap 'exit 130' INT && trap 'exit 143' TERM && \
	  export MIX_ENV=prod MIX_BUILD_ROOT="$$d" && \
	  mix deps.get && \
	  mix deps.compile --force && \
	  mix compile --warnings-as-errors
	@echo ">> precheck OK — safe to push"

# ── Format enforcement ───────────────────────────────────────────────────────
# See .githooks/pre-commit + .github/workflows/elixir.yml `format` job.
# Task #29 — eliminate recurring "mix format pass" hotfixes (PR #58, #59).

hooks: ## Install repo hooks (.githooks/) into git config — enables pre-commit format check
	git config core.hooksPath .githooks
	@echo ">> core.hooksPath=.githooks — pre-commit format check active."
	@echo "   Bypass with: git commit --no-verify (CI will still block the PR)."

format: ## Run mix format on api/ (writes changes)
	cd api && mix format

format-check: ## Run mix format --check-formatted on api/ (read-only, mirrors CI gate)
	cd api && mix format --check-formatted

# cloud/ IS NOT api/. The Cloud gate (.github/workflows/cloud.yml, compile job)
# formats with the Elixir in deploy/image.tool-versions while this fleet's Macs
# run 1.19.x, and the two formatters DISAGREE — so `cd cloud && mix format
# --check-formatted` can exit 0 on bytes the gate reds (task-417026dfc4826971,
# PR #17482). The target below reads that pin, OBTAINS that Elixir, and runs the
# gate's own command under it. Never restate the version here.
cloud-format-check: ## Run cloud/'s format gate under the Elixir the gate pins (NOT your PATH's)
	bash scripts/cloud-format-check.sh

# ── Setup ────────────────────────────────────────────────────────────────────

setup: ## First-time setup on a fresh server (run deploy.sh instead)
	@echo "Run: ssh root@YOUR_VPS 'bash -s' < deploy.sh"

help: ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | sort | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-15s\033[0m %s\n", $$1, $$2}'

.DEFAULT_GOAL := help
