<!-- doc-tier: human | canonical-for: cmd-binaries | budget: 450tok -->
# cmd/

One folder per Go binary. Each `main.go` starts with a comment that says what
the binary does and how to run it.

| Folder | What it is | Built or shipped by | Runs on |
|---|---|---|---|
| `barkpark` | The `bp` CLI, and the TUI when run with no arguments | `make cli-build` / `make cli-release` (`cli-release.yml` publishes); `make build` → `bin/barkpark-tui`; `deploy/instance-deploy.sh` | Laptops and the content box |
| `barkpark-agent` | On-box agent: reports health, runs approved commands | `deploy/instance-deploy.sh`, `scripts/apply-update.sh` | Each Barkpark server |
| `barkpark-provisioner` | Cloud warm-pool worker: drains provision jobs | `deploy.yml` control-plane job (cross-built, shipped as `bp-provisioner`) | Control plane |
| `barkpark-builder` | Cloud build plane: builds deployment images | `deploy/site-runtime-install.sh` | Build host |
| `barkpark-runtime` | Cloud deploy executor: runs images blue/green behind Caddy | `deploy/site-runtime-install.sh` | Customer serving box |
| `barkpark-chat-host` | Runs chat turns on a user's own machine (`enroll`, then `run`) | Nothing: no release ships it | The user's machine |
| `pdrender-wasm` | The pdrender TUI renderer as WebAssembly for the browser reader | `make wasm` (`pdrender-wasm.yml` checks it) | Browser |

## Getting barkpark-chat-host

Studio's chat-host page and `bp chat-host` expect `barkpark-chat-host` on the
machine's PATH, but no workflow or release builds it. From a checkout:

```sh
go build -o "$HOME/.local/bin/barkpark-chat-host" ./cmd/barkpark-chat-host
```

(`bp chat-host add --bin <path>` takes another location.)
