<!-- doc-tier: human | canonical-for: self-host-vps | budget: 1400tok -->
# Self-host Barkpark on your own server

This guide runs Barkpark with Docker Compose on one Linux server: a VPS from any provider, or a machine of your own. It ends with the admin token as the last line of output. The compose stack is experimental.

After the image is built, the steps take a few minutes. The `compose-smoke` workflow runs them on a fresh runner on every main commit, and fails when they take longer than 10 minutes.

On Azure with Microsoft sign-in, follow the [Azure guide](SELF-HOST.md) instead. For a server on your own computer, use the [Quick start](../../README.md#quick-start).

## What you need

- A Linux server with 2 vCPU, 4 GB RAM and 10 GB free disk.
- Docker Engine with the compose plugin, git, curl and openssl. `docker compose version` must answer. On Ubuntu, `curl -fsSL https://get.docker.com | sh` installs Docker.
- For HTTPS: a DNS name for the server, and ports 80 and 443 open.

## 1. Get the code

<!-- run hook=clone -->
```sh
git clone --depth 1 https://github.com/FRIKKern/barkpark.git ~/barkpark
```

## 2. Write the settings file

The secrets are generated on the server and stay in `~/barkpark/.env`, which only your user can read. Replace `<host>` with the server's DNS name or IP address, or with `localhost` for a quick try. If a `.env` already exists, the block keeps it, because new keys would lock you out of the data the old ones encrypted.

<!-- run -->
```sh
cd ~/barkpark
if [ -e .env ]; then echo "keeping the existing .env"; else
  umask 077
  cat > .env <<EOF
SECRET_KEY_BASE=$(openssl rand -base64 64 | tr -d '\n')
BARKPARK_CLOAK_KEY=$(openssl rand -base64 32)
BARKPARK_KEK=$(openssl rand -base64 32)
PREVIEW_JWT_SECRET=$(openssl rand -base64 32)
BARKPARK_RELEASE_CAPTURE_HMAC_SECRET=$(openssl rand -base64 32)
BARKPARK_SEED_ADMIN_TOKEN=bp_admin_$(openssl rand -hex 24)
PHX_HOST=<host>
PHX_SCHEME=http
EOF
fi
```

## 3. Start Barkpark

The first start builds the server image from source, which takes about 4 minutes on a 4-core machine and longer on 2 vCPU. Then the server runs its migrations and seeds the clean profile: a welcome Paper and the admin token from `.env`.

<!-- run -->
```sh
cd ~/barkpark
docker compose up -d --build
```

Port 4000 is now open to anyone who can reach the server, over plain HTTP. Block it in the firewall until step 6 is done, or use the server only on a private network.

## 4. Wait for it, then print the admin token

<!-- run -->
```sh
cd ~/barkpark
for i in $(seq 120); do curl -fsS -o /dev/null http://localhost:4000/status.json && break; sleep 5; done
curl -fsS -o /dev/null http://localhost:4000/status.json
echo "Studio: http://<host>:4000/studio"
echo "Admin token (keep it secret; it also stays in ~/barkpark/.env):"
sed -n 's/^BARKPARK_SEED_ADMIN_TOKEN=//p' .env
```

The last line is the admin token. bp and the HTTP API take it as a bearer token.

## 5. Connect bp from your computer

Install bp with the [Quick start](../../README.md#quick-start) installer, then paste the token when bp reads it:

```sh
bp setup --target connect --server http://<host>:4000 --token -
```

## 6. HTTPS

A public server needs HTTPS. There are two ways:

- From your computer, `bp setup --target deploy --ssh-host root@<host> --domain <DNS name>` installs the same server image with PostgreSQL and Caddy, and Caddy gets a Let's Encrypt certificate. See [Deploy](QUICKSTART.md#deploy).
- Or keep this stack and put your own TLS proxy in front of port 4000. Set `PHX_HOST=<DNS name>` and `PHX_SCHEME=https` in `.env`, then run `docker compose up -d`.

## Update and stop

```sh
cd ~/barkpark && git pull && docker compose up -d --build   # update
cd ~/barkpark && docker compose down                         # stop; the data stays in Docker volumes
```

`docker compose down -v` also deletes the database and uploads.
