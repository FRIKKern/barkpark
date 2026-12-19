import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/barkpark start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :barkpark, BarkparkWeb.Endpoint, server: true
end

# Server-owned CycleFleet release capture. The bearer token is passed only to
# the isolated reader processes and is never persisted in the challenge. The
# executable paths must be absolute; the adapter rejects relative/path-search
# execution so a user-controlled working directory cannot select a binary.
for {env_name, config_key} <- [
      {"BARKPARK_RELEASE_CAPTURE_TOKEN", :cycle_release_capture_token},
      {"BARKPARK_RELEASE_CAPTURE_BP_PATH", :cycle_release_capture_bp_path},
      {"BARKPARK_DEPLOYMENT_DIGEST", :release_deployment_digest},
      {"BARKPARK_PUBLISH_PERMISSION_CUTOVER", :publish_permission_cutover}
    ] do
  case System.get_env(env_name) do
    value when is_binary(value) and value != "" -> config :barkpark, config_key, value
    _ -> :ok
  end
end

require Logger

# BARKPARK_RELEASE_CAPTURE_HMAC_SECRET authenticates server-owned reader
# evidence — the CycleFleet release-gate captures and the public-smoke
# attestation. It is DELIBERATELY OPTIONAL, on exactly the contract
# CONNECTORS_CONNECT_SECRET states further down this file: absent ⇒ the one
# feature that needs it refuses, and an instance that never runs a release gate
# is a normal instance.
#
# WHY THIS NEVER RAISES. It did raise, from 12c903782 (2026-07-19) until this
# block, and the 2026-09-19 fleet migration-lag census
# (tooling/grip/ledger/fleet-migration-lag-census-2026-09-19.md) measured the
# cost. runtime.exs is evaluated for EVERY prod Mix invocation — `mix
# ecto.migrate` included (scripts/deploy-rebuild.sh, deploy/instance-deploy.sh)
# — so a box without the secret could not migrate, could not even be TOLD its
# schema was behind, while `git pull` kept fast-forwarding HEAD past it. Three
# warm boxes were crashlooping (NRestarts 585206 / 208412 / 363216) on
# `/opt/barkpark/api/config/runtime.exs:44: (file)`, schema pinned at
# 20260705260000 and 28-52 days behind HEAD; a 2x5 control held in both
# directions — every box carrying the key was current, every box without it was
# stuck. The invariant this block now keeps: a missing FEATURE secret must
# refuse to SERVE the feature, and must never refuse to MIGRATE or to boot the
# release for a maintenance task.
#
# The refusal is NOT dropped, it MOVED to the feature boundary:
# `Barkpark.CycleFleet`'s `put_release_capture_hmac_secret/0` returns
# `{:error, :release_capture_signing_unavailable}` for a missing or short
# secret, and both signing transactions (activate + public smoke) roll back on
# it, so nothing is ever signed with an absent or weak key.
#
# `Logger.warning`, NOT `Logger.info`: runtime.exs is evaluated BEFORE the
# Logger application starts, so the `:logger` primary level is still the Erlang
# default `:notice` and a `Logger.info` line here produces NO OUTPUT AT ALL —
# see the BARKPARK_KEK_PREVIOUS block below for the same reasoning and its
# control run. The line prints the LENGTH, never the value.
case System.get_env("BARKPARK_RELEASE_CAPTURE_HMAC_SECRET") do
  secret when is_binary(secret) and byte_size(secret) >= 32 ->
    config :barkpark, :cycle_release_capture_hmac_secret, secret

  other ->
    if config_env() == :prod do
      got =
        case other do
          nil -> "it is not set"
          "" -> "it is set but empty"
          short -> "got #{byte_size(short)} bytes"
        end

      Logger.warning("""
      BARKPARK_RELEASE_CAPTURE_HMAC_SECRET must be at least 32 bytes (#{got}) \
      — the CycleFleet release-capture surface is DISABLED on this box.

      Every other endpoint serves normally and `mix ecto.migrate` runs, by \
      design: this file must never refuse to migrate for a feature the box may \
      not use (fleet migration-lag census, 2026-09-19). A database that has \
      not applied migration 20260719020100 is the exception: that migration \
      needs the secret, and Barkpark.Release.migrate stops before it starts. Activating a release \
      gate or passing a public smoke will refuse with \
      :release_capture_signing_unavailable until the secret is set.

      Generate one: openssl rand -base64 32 — and set \
      BARKPARK_RELEASE_CAPTURE_HMAC_SECRET in .env (compose) or \
      /opt/barkpark/.env, then restart. This line never echoes the value. \
      #{Barkpark.SetupDocs.see(:settings_file)}
      """)
    end
end

# Missing required settings, listed together. Each setting below also has its
# own refusal further down, which names one setting and how to fix it. When two
# or more are missing, this stops the boot first with one line for each, so an
# operator fixes them in one pass. One missing setting still gets its own
# refusal. `bp instance check` reports the same names before the server starts.
if config_env() == :prod do
  missing_required =
    for name <-
          ~w(DATABASE_URL PHX_HOST SECRET_KEY_BASE BARKPARK_CLOAK_KEY BARKPARK_KEK PREVIEW_JWT_SECRET),
        System.get_env(name) in [nil, ""],
        do: name

  if length(missing_required) >= 2 do
    raise "required settings are missing:\n" <>
            Enum.map_join(missing_required, "\n", &"  #{&1} is not set") <>
            "\nSet each one, or write a complete env file with bp instance init. " <>
            Barkpark.SetupDocs.see(:settings_file)
  end
end

# SECRET_KEY_BASE, read and validated ONCE for every consumer (the endpoint
# and the media-signing derive below both use this binding). The predicate is
# on the RAW env string — at least 64 bytes, never trimmed, never decoded:
# Plug enforces a 64-byte minimum at first session use, so a shorter value
# boots clean and then 500s on /login and /studio. Prod refuses at boot with
# the message below instead; dev/test keep their config-file defaults (nil
# here). The refusal prints the LENGTH, never the value.
secret_key_base =
  case System.get_env("SECRET_KEY_BASE") do
    skb when is_binary(skb) and byte_size(skb) >= 64 ->
      skb

    other ->
      if config_env() == :prod do
        got =
          case other do
            nil -> "it is not set"
            short -> "got #{byte_size(short)} bytes"
          end

        raise """
        SECRET_KEY_BASE must be at least 64 bytes (#{got}).

        Phoenix derives cookie/session signing keys from it; Plug enforces a
        64-byte minimum at first session use — a shorter value boots clean,
        then 500s on /login and /studio.

        Generate one: openssl rand -base64 64 — and set SECRET_KEY_BASE in
        .env (compose) or /opt/barkpark/.env.

        #{Barkpark.SetupDocs.see(:keys)}
        """
      end
  end

# Continuous-canvas editor cutover: ON by default in PRODUCTION (the unified
# <bp-paper-canvas> Obsidian-style editor). Dev/test stay OFF (the per-block
# <bp-paper-editor>) so the flag-OFF byte-identical guarantee and its tests hold.
# PaperCanvas.paper_canvas_enabled?/0 reads BARKPARK_PAPER_CANVAS at request time, so
# this is an overridable DEFAULT — set BARKPARK_PAPER_CANVAS=0 in the prod env to roll
# back instantly (no code redeploy); flag-off is byte-identical, no data migration.
if config_env() == :prod and System.get_env("BARKPARK_PAPER_CANVAS") in [nil, ""] do
  System.put_env("BARKPARK_PAPER_CANVAS", "1")
end

# studio-anonymous-default-lockdown: production Studio requires a login by
# default — the anonymous Default-workspace demo posture is an explicit
# opt-in for self-hosters who WANT a public demo box. Published papers stay
# world-readable regardless (the reader surface doesn't carry this flag).
if config_env() == :prod do
  config :barkpark,
         :public_demo_studio,
         System.get_env("BARKPARK_PUBLIC_DEMO_STUDIO") in ["1", "true"]
end

# The publish wall is ON for every prod node unless the installing door
# declares it off with a falsy BARKPARK_AUTHORING_WALL (task-8edd8e147c648a36):
# guerrilla, the control plane's boxes and compose installs keep it;
# @barkpark/engine passes BARKPARK_AUTHORING_WALL=off.
if config_env() == :prod do
  config :barkpark,
         :authoring_wall,
         System.get_env("BARKPARK_AUTHORING_WALL") not in ["0", "false", "no", "off"]
end

# staging-barkpark identity tag: BARKPARK_ENV names WHICH instance this is
# ("staging", "prod", …) so the Studio chrome renders an unmissable banner.
# This is an IDENTITY label, NOT MIX_ENV — a prod-compiled release runs on the
# staging box with BARKPARK_ENV=staging. Raw lowercased string; stays nil when
# unset or empty (same opt-in shape as BARKPARK_PUBLIC_DEMO_STUDIO above).
if config_env() == :prod do
  case System.get_env("BARKPARK_ENV") do
    v when is_binary(v) and v != "" ->
      config :barkpark, :instance_env, String.downcase(v)

    _ ->
      :ok
  end
end

# Studio tmux console: ON by default on every Studio (admin-gated; auto-refused
# on any host where public_demo_studio is on). Opt OUT per host by setting
# BARKPARK_TMUX_CONSOLE to a falsy value. Merge keeps the compiled backend.
if System.get_env("BARKPARK_TMUX_CONSOLE") in ["0", "false", "no", "off"] do
  config :barkpark, :tmux_console, enabled: false
end

# Studio Claude chat: ON by default wherever the `claude` binary is installed
# (admin-gated; auto-refused on any host where public_demo_studio is on). Opt
# OUT per host by setting BARKPARK_CLAUDE_CHAT to a falsy value.
if System.get_env("BARKPARK_CLAUDE_CHAT") in ["0", "false", "no", "off"] do
  config :barkpark, :claude_chat, enabled: false
end

# Capability switches for the non-plugin subsystems (task-2f59ba23bcad333e,
# `Barkpark.Capability`): studio_chat, cycle_fleet, epic_fleet. All ON unless
# listed here, e.g. BARKPARK_CAPABILITIES_OFF=studio_chat,cycle_fleet. An OFF
# subsystem starts no processes and its routes answer 404. This is the whole
# Studio Chat subsystem; BARKPARK_CLAUDE_CHAT above only turns off the Claude
# provider inside it. An unknown name refuses the boot.
case System.get_env("BARKPARK_CAPABILITIES_OFF") do
  off when is_binary(off) and off != "" ->
    config :barkpark, Barkpark.Capability, Barkpark.Capability.parse_off_list(off)

  _ ->
    :ok
end

# The shape this node runs in: cloud, solo or app (`Barkpark.Shape`,
# docs/contracts/product-era.md). Declared by the installing door, reported in
# /status.json, never read by core to branch. Unset or empty reports null
# (undeclared); an unknown name refuses the boot.
case System.get_env("BARKPARK_SHAPE") do
  shape when is_binary(shape) and shape != "" ->
    config :barkpark, :shape, Barkpark.Shape.parse!(shape)

  _ ->
    :ok
end

# The container image reference the installer pinned, such as
# ghcr.io/frikkern/barkpark:0.2.28. One image carries several tags, so the
# image cannot know which one was pulled; deploy/azure/main.bicep passes its
# `image` parameter. Reported in /status.json as `image`, null when unset.
case System.get_env("BARKPARK_IMAGE") do
  image when is_binary(image) and image != "" ->
    config :barkpark, :image, String.trim(image)

  _ ->
    :ok
end

# Write admission for a dedicated managed instance (Barkdown migration, C083).
# Both variables are required to enable it; a half-configured pair refuses the
# boot rather than starting a server that silently admits every write.
# BARKPARK_WRITE_ADMISSION_INITIALIZE=1 provisions a new journal once and
# refuses an existing file.
case {System.get_env("BARKPARK_WRITE_ADMISSION_INSTANCE"),
      System.get_env("BARKPARK_WRITE_ADMISSION_JOURNAL")} do
  {nil, nil} ->
    :ok

  {instance, journal}
  when is_binary(instance) and instance != "" and is_binary(journal) and journal != "" ->
    config :barkpark, :write_admission,
      enabled: true,
      instance_id: instance,
      journal: journal,
      initialize: System.get_env("BARKPARK_WRITE_ADMISSION_INITIALIZE") == "1"

  _ ->
    raise "BARKPARK_WRITE_ADMISSION_INSTANCE and BARKPARK_WRITE_ADMISSION_JOURNAL must be set together"
end

# "Log in with Barkpark Cloud" (instance-login handoff): on a cloud-managed
# instance, the control plane's public origin here puts the cloud sign-in
# button on /login. The button deep-links to the cloud SPA, which mints a
# login ticket via the existing studio-link route and lands the user back
# signed in. Unset → the button never renders (e.g. plain self-host).
case System.get_env("BARKPARK_CLOUD_URL") do
  url when is_binary(url) and url != "" ->
    config :barkpark, :cloud_login_url, url

  _ ->
    :ok
end

# REQUEST-LINE CEILING (pds-bl-bandit-request-line-ceiling). Bandit caps the
# HTTP/1 request line at max_request_line_length bytes. The request line is
# METHOD + space + TARGET + " HTTP/1.1" + CRLF, so a GET target (path plus query
# string) may be at most 32_768 - 4 - 9 - 2 = 32_753 bytes and a POST target
# 32_752. Past it Bandit answers 414 with an empty body before any plug runs and
# logs a Bandit.HTTPError "Request URI is too long" (grep journalctl for that).
# Bandit's default is 10_000. It is raised because @sanity/client sends a GROQ
# query as a GET until its encoded query and params pass 11_264 characters,
# Sanity's own limit, and only then switches to POST: at 10_000 every query
# between the two answered 414. 32_768 holds every GET the client sends with
# room for the path; a longer query goes as POST, in the request body.
config :barkpark, BarkparkWeb.Endpoint,
  http: [
    port: String.to_integer(System.get_env("PORT", "4000")),
    http_1_options: [max_request_line_length: 32_768]
  ]

cloak_key =
  case System.get_env("BARKPARK_CLOAK_KEY") do
    nil ->
      if config_env() == :prod do
        raise """
        BARKPARK_CLOAK_KEY is not set.

        Generate one with:
            openssl rand -base64 32
        and add to /opt/barkpark/.env as BARKPARK_CLOAK_KEY=<value>.

        This MUST be independent of SECRET_KEY_BASE so that key rotation
        in either system does not invalidate the other.

        #{Barkpark.SetupDocs.see(:keys)}
        """
      else
        # Dev/test fallback — documented constant; rotation in dev does not matter.
        "DEV-ONLY-cloak-key-do-not-use-in-prod-32"
      end

    val ->
      val
  end

# Cloak key rotation (docs/setup/SELF-HOST-OPERATIONS.md#cloak-key). Each
# ciphertext carries its cipher's tag, "AES.GCM.V<version>". While
# BARKPARK_CLOAK_KEY_PREVIOUS holds the old key, a retired cipher tagged one
# version lower opens the rows sealed under it, and
# Barkpark.Release.recloak/0 re-encrypts them under the current key.
cloak_key_version =
  case Integer.parse(System.get_env("BARKPARK_CLOAK_KEY_VERSION", "1")) do
    {version, ""} when version >= 1 ->
      version

    _ ->
      raise """
      BARKPARK_CLOAK_KEY_VERSION must be a whole number of 1 or more.

      Leave it unset (1) until the first rotation, then raise it by one with
      each new BARKPARK_CLOAK_KEY. #{Barkpark.SetupDocs.see(:keys)}
      """
  end

cloak_key_previous =
  case System.get_env("BARKPARK_CLOAK_KEY_PREVIOUS") do
    nil -> nil
    val -> if String.trim(val) == "", do: nil, else: val
  end

if cloak_key_previous && cloak_key_version < 2 do
  raise """
  BARKPARK_CLOAK_KEY_PREVIOUS is set, but BARKPARK_CLOAK_KEY_VERSION is #{cloak_key_version}.

  Raise BARKPARK_CLOAK_KEY_VERSION by one together with the new
  BARKPARK_CLOAK_KEY, so rows sealed under the previous key can still be read.
  #{Barkpark.SetupDocs.see(:keys)}
  """
end

# Once a rotation has started (BARKPARK_CLOAK_KEY_PREVIOUS or
# BARKPARK_CLOAK_KEY_VERSION set) the new key must be a real one: set, the
# base64 of at least 32 random bytes (openssl rand -base64 32), and not the
# previous key again, which would quietly keep the key being retired. The
# previous key is the old one as it was, so it is only held to the 32-character
# floor bp instance check sets. Neither setting set: the key is used as before,
# whatever its shape, so an existing instance boots unchanged.
if cloak_key_previous || System.get_env("BARKPARK_CLOAK_KEY_VERSION") do
  current = System.get_env("BARKPARK_CLOAK_KEY")

  cond do
    current == nil or String.trim(current) == "" ->
      raise """
      BARKPARK_CLOAK_KEY is not set, but BARKPARK_CLOAK_KEY_VERSION or
      BARKPARK_CLOAK_KEY_PREVIOUS is.

      A rotation needs the new key: generate one with openssl rand -base64 32.
      #{Barkpark.SetupDocs.see(:keys)}
      """

    not match?({:ok, <<_::binary-size(32), _::binary>>}, Base.decode64(current)) ->
      raise """
      BARKPARK_CLOAK_KEY must be the base64 encoding of at least 32 random bytes
      once BARKPARK_CLOAK_KEY_VERSION or BARKPARK_CLOAK_KEY_PREVIOUS is set.

      Generate one with openssl rand -base64 32. #{Barkpark.SetupDocs.see(:keys)}
      """

    cloak_key_previous && String.length(cloak_key_previous) < 32 ->
      raise """
      BARKPARK_CLOAK_KEY_PREVIOUS is shorter than 32 characters.

      It must be the old BARKPARK_CLOAK_KEY exactly as it was; check it was not
      cut off when it was copied. #{Barkpark.SetupDocs.see(:keys)}
      """

    cloak_key_previous && cloak_key_previous == current ->
      raise """
      BARKPARK_CLOAK_KEY_PREVIOUS is the same as BARKPARK_CLOAK_KEY.

      A rotation needs a new BARKPARK_CLOAK_KEY (openssl rand -base64 32); the
      old key goes in BARKPARK_CLOAK_KEY_PREVIOUS. #{Barkpark.SetupDocs.see(:keys)}
      """

    true ->
      :ok
  end
end

cloak_cipher = fn key, version ->
  {Cloak.Ciphers.AES.GCM,
   tag: "AES.GCM.V#{version}", key: :crypto.hash(:sha256, key), iv_length: 12}
end

config :barkpark, Barkpark.Vault,
  ciphers:
    [default: cloak_cipher.(cloak_key, cloak_key_version)] ++
      if(cloak_key_previous,
        do: [retired: cloak_cipher.(cloak_key_previous, cloak_key_version - 1)],
        else: []
      )

# ── Connectors: the connect seam (connectors D50) ──────────────────────────
#
# CONNECTORS_CONNECT_SECRET is the SAME value the bridge reads — it is the HMAC
# key for connect tickets, generated ONCE by deploy/instance-deploy.sh into
# /opt/barkpark/.env and copied into /etc/barkpark/connectors.env. It is
# deliberately OPTIONAL: absent ⇒ no connect seam (the bridge does not mount the
# connect routes, Studio's catalog renders read-only with a banner). NEVER raise
# on a missing secret — an instance without connectors is a normal instance, and
# a boot failure here would take the whole app down for a feature it does not use.
#
# CONNECTORS_BRIDGE_URL points at the bridge's LOOPBACK listener. The default
# matches instance-deploy.sh's CONNECTORS_HTTP_ADDR (127.0.0.1:4020) +
# CONNECTORS_PATH_PREFIX (/connectors); override only if those move.
#
# The OAuth client config for Slack + Linear is plumbed here too (connectors
# D171): catalog.ex's slack_oauth_config/0 + linear_oauth_config/0 read
# :slack_client_id / :slack_redirect_uri / :linear_client_id /
# :linear_redirect_uri from THIS keyword block — without these reads those keys
# are never written and both OAuth cards sit permanently in the honest
# not-configured gate. These names are NOT secret-shaped (no TOKEN/SECRET/KEY
# suffix) — client ids + redirect URIs are public. The redirect_uri values MUST
# byte-match the bridge callback (<public>+<pathPrefix>/oauth/<provider>/callback)
# — Linear revalidates it at token exchange. Absent ⇒ nil ⇒ not-configured gate
# unchanged; the cards light up for free once a human registers the OAuth apps.
connectors_env =
  [
    connect_secret: System.get_env("CONNECTORS_CONNECT_SECRET"),
    bridge_url: System.get_env("CONNECTORS_BRIDGE_URL"),
    slack_client_id: System.get_env("CONNECTORS_SLACK_CLIENT_ID"),
    slack_redirect_uri: System.get_env("CONNECTORS_SLACK_REDIRECT_URI"),
    linear_client_id: System.get_env("CONNECTORS_LINEAR_CLIENT_ID"),
    linear_redirect_uri: System.get_env("CONNECTORS_LINEAR_REDIRECT_URI")
  ]
  |> Enum.reject(fn {_k, v} -> is_nil(v) or String.trim(v) == "" end)

if connectors_env != [] do
  config :barkpark, Barkpark.Connectors, connectors_env
end

require Logger

# MEDIUM-9: BARKPARK_KEK_PREVIOUS (comma-separated Base64 keys, oldest-last)
# lets `DataKeys.rewrap_all/0` complete a KEK rotation — it unwraps blobs
# sealed by a prior KEK and re-wraps them under the current one. Set it to the
# OLD BARKPARK_KEK during the rotation window, then clear it once rewrap_all
# has run. Absent -> no fallback (single-key behaviour, unchanged).
#
# Blank entries are NOT an error: they are stripped here, so a stray or
# trailing comma still boots (the pre-existing tolerance, unchanged).
kek_previous_entries =
  System.get_env("BARKPARK_KEK_PREVIOUS", "")
  |> String.split(",", trim: true)
  |> Enum.map(&String.trim/1)
  |> Enum.reject(&(&1 == ""))

# A malformed entry is DISCARDED IN SILENCE by `Barkpark.Crypto.LocalKek.keys/0`
# (`Enum.filter(&match?(<<_::binary-size(32)>>, &1))`), so every blob sealed
# under that KEK becomes permanently undecryptable with no diagnostic at either
# end. We therefore AUDIT every set entry here, under exactly the primary
# BARKPARK_KEK's contract (base64 of exactly 32 raw bytes), and record the
# verdict so `Barkpark.Status` can surface it on /status.json.
#
# WHY THIS ONLY WARNS AND DOES NOT REFUSE THE BOOT. Refusing is the stronger,
# more correct behaviour and it WAS implemented on this branch — see commit
# cb3bb6d58 in this branch's history for the raise block. It is deliberately
# NOT shipped: api/** auto-deploys on merge, and a refusal would brick the
# boot of a production box whose live BARKPARK_KEK_PREVIOUS value nobody could
# read first. The refusal is deferred to task-ef0c59e4fd3fc985, which is
# blocked on the owner reading that live value.
#
# SCOPE DECISION (previously unstated): the audit runs ONLY when a primary
# BARKPARK_KEK is set. With no primary KEK this file never configures
# `previous_keys` at all, so the entries are not merely discarded — they are
# never consumed by anything, and a "discarded" verdict about them would be
# false. That state is recorded as `checked: false`, which is DISTINCT from
# "checked and clean" so a reader can never mistake one for the other.
kek_previous_audit =
  if System.get_env("BARKPARK_KEK") do
    malformed_positions =
      kek_previous_entries
      |> Enum.with_index(1)
      |> Enum.reject(fn {entry, _position} ->
        match?({:ok, <<_::binary-size(32)>>}, Base.decode64(entry))
      end)
      |> Enum.map(fn {_entry, position} -> position end)

    %{
      checked: true,
      discarded: length(malformed_positions),
      positions: malformed_positions
    }
  else
    %{checked: false, discarded: 0, positions: []}
  end

config :barkpark, Barkpark.Crypto.LocalKek, kek_previous_audit: kek_previous_audit

# `Logger.warning`, NOT `Logger.info`: runtime.exs is evaluated BEFORE the
# Logger application starts, so the `:logger` primary level is still the Erlang
# default `:notice`. A `Logger.info` line here produces NO OUTPUT AT ALL —
# proved by control run — which would be a fix that ships the exact silence the
# defect was filed for. The positions are named; the ENTRIES NEVER ARE (key
# material). /status.json carries the same verdict for anyone who does not read
# boot logs — see `Barkpark.Status.kek_previous_component/0`.
if kek_previous_audit.discarded > 0 do
  Logger.warning("""
  BARKPARK_KEK_PREVIOUS: #{kek_previous_audit.discarded} entr#{if kek_previous_audit.discarded == 1, do: "y is", else: "ies are"} NOT the base64 encoding of exactly 32 raw bytes, \
  at 1-based position#{if kek_previous_audit.discarded == 1, do: "", else: "s"} #{Enum.join(kek_previous_audit.positions, ", ")}.

  Barkpark.Crypto.LocalKek will DISCARD #{if kek_previous_audit.discarded == 1, do: "it", else: "them"} silently, so every blob sealed under \
  that KEK stays permanently undecryptable and `DataKeys.rewrap_all/0` cannot complete the rotation. \
  Fix or remove the named position(s) and restart; clear BARKPARK_KEK_PREVIOUS entirely once rewrap_all/0 has run. \
  This line never echoes the entry itself. The same verdict is published on /status.json as the `kek_previous` component.
  """)
end

# Master KEK for envelope encryption (core auth/secrets, Phase 0). The dev/test
# default lives in config/config.exs; here we OVERRIDE from BARKPARK_KEK and
# REQUIRE it in prod. Base64 of exactly 32 raw bytes — generate with
# `openssl rand -base64 32`. MUST be independent of BARKPARK_CLOAK_KEY and
# SECRET_KEY_BASE. A SET value is validated in EVERY env (an empty or
# wrong-length key would otherwise pass boot and only be rejected by LocalKek
# at the FIRST encrypted-field seal, an unbounded time after boot); the
# nil branch stays prod-gated.
case System.get_env("BARKPARK_KEK") do
  nil ->
    if config_env() == :prod do
      raise """
      BARKPARK_KEK is not set.

      Generate a base64 32-byte key and add it to /opt/barkpark/.env as
      BARKPARK_KEK=<value>. It MUST be independent of BARKPARK_CLOAK_KEY and
      SECRET_KEY_BASE. Without it, content fields marked `encrypted: true`
      cannot be sealed.

      #{Barkpark.SetupDocs.see(:keys)}
      """
    end

  kek ->
    case Base.decode64(kek) do
      {:ok, raw} when byte_size(raw) == 32 ->
        :ok

      _ ->
        raise """
        BARKPARK_KEK must be the base64 encoding of exactly 32 raw bytes.

        Generate one: openssl rand -base64 32 — it MUST be independent of
        BARKPARK_CLOAK_KEY and SECRET_KEY_BASE; LocalKek would otherwise
        reject this key at the FIRST encrypted-field seal, an unbounded time
        after boot.

        #{Barkpark.SetupDocs.see(:keys)}
        """
    end

    config :barkpark, Barkpark.Crypto.LocalKek,
      key: kek,
      previous_keys: kek_previous_entries,
      version: String.to_integer(System.get_env("BARKPARK_KEK_VERSION", "1"))
end

# Bokbasen credentials (Phase 7 / OnixEdit plugin, WI2). Read from OS env in
# every environment so dev can `source deploy/bokbasen.env` and prod can rely
# on systemd's EnvironmentFile=. Missing values fall back to the encrypted
# plugin_settings row at lookup time — see
# `Barkpark.Plugins.OnixEdit.Bokbasen.Settings`. The HTTP client (WI3) and
# the Oban worker (WI4) read this via `get_credentials/0`.
bokbasen_env_keys = [
  api_base: System.get_env("BOKBASEN_API_BASE"),
  oauth_token_url: System.get_env("BOKBASEN_OAUTH_TOKEN_URL"),
  client_id: System.get_env("BOKBASEN_CLIENT_ID"),
  client_secret: System.get_env("BOKBASEN_CLIENT_SECRET"),
  client_role: System.get_env("BOKBASEN_CLIENT_ROLE")
]

bokbasen_env =
  bokbasen_env_keys
  |> Enum.reject(fn {_k, v} -> is_nil(v) or v == "" end)

if bokbasen_env != [] do
  config :barkpark, Barkpark.Plugins.OnixEdit.Bokbasen, bokbasen_env
end

# Per-kind default token expiry (task-a0f8cfd7f4800236). Unset = the shipped nil
# (config.exs): no default, no behaviour change. A value must be a positive
# integer number of days; `Barkpark.Auth.TokenExpiry` refuses one above the
# kind's max age (api 365, share 365) at mint.
token_default_expiry_days =
  for {kind, env_name} <- [
        api: "BARKPARK_TOKEN_DEFAULT_EXPIRY_DAYS_API",
        share: "BARKPARK_TOKEN_DEFAULT_EXPIRY_DAYS_SHARE"
      ],
      raw = System.get_env(env_name),
      raw not in [nil, ""],
      into: %{} do
    case Integer.parse(raw) do
      {days, ""} when days > 0 -> {kind, days}
      _ -> raise "#{env_name} must be a positive integer number of days, got: #{inspect(raw)}"
    end
  end

if token_default_expiry_days != %{} do
  config :barkpark,
         :token_default_expiry_days,
         Map.merge(%{api: nil, share: nil}, token_default_expiry_days)
end

# Indx search-engine credentials (retriever seam). `Barkpark.Plugins.Indx.Settings`
# reads these from `Application.get_env(:barkpark, Barkpark.Plugins.Indx)` (env
# wins, else the encrypted plugin_settings row, else defaults) — but nothing
# populated that app-env key, so api_base/user_email/user_password resolved to
# nil and Indx.Auth raised "user_password not configured", failing every
# rebuild. Map the INDX_* OS env vars here, mirroring the Bokbasen block above.
# (INDX_INCREMENTAL_UPSERT is read directly via System.get_env in Settings, so
# it is intentionally not mapped here.)
indx_env =
  [
    api_base: System.get_env("INDX_API_BASE"),
    user_email: System.get_env("INDX_USER_EMAIL"),
    user_password: System.get_env("INDX_USER_PASSWORD"),
    # v5: team that owns the datasets (route scope) + static JWT API token from
    # the Indx portal (/Account/ApiKey). Setting INDX_TEAM flips the client to
    # v5 team-scoped routes + token auth; until both are set, legacy behavior.
    team: System.get_env("INDX_TEAM"),
    api_token: System.get_env("INDX_API_TOKEN")
  ]
  |> Enum.reject(fn {_k, v} -> is_nil(v) or v == "" end)

if indx_env != [] do
  config :barkpark, Barkpark.Plugins.Indx, indx_env
end

# One-way PULL sync source (Barkpark.Sync). `Barkpark.Sync.Settings.load/0`
# reads these from `Application.get_env(:barkpark, Barkpark.Sync)` (env wins,
# else the config.exs `enabled: false` default). Placed OUTSIDE the
# `config_env() == :prod` guard so it applies in all envs — exactly the
# Indx/Bokbasen idiom above. DORMANT unless a source is configured AND
# BARKPARK_SYNC_ENABLED is truthy; `enabled?/0` additionally requires
# url+token+dataset all present, so a partial config can never accidentally
# start the puller.
sync_env =
  [
    url: System.get_env("BARKPARK_SYNC_URL"),
    token: System.get_env("BARKPARK_SYNC_TOKEN"),
    workspace: System.get_env("BARKPARK_SYNC_WORKSPACE"),
    project: System.get_env("BARKPARK_SYNC_PROJECT"),
    dataset: System.get_env("BARKPARK_SYNC_DATASET")
  ]
  |> Enum.reject(fn {_k, v} -> is_nil(v) or v == "" end)

if sync_env != [] do
  # PUSH knobs (P2). `push_enabled` is a SEPARATE flag from `enabled` (pull):
  # push stays OFF unless explicitly requested, even when pull is on
  # (default-off, invariant #2). Batch size / interval are pure tunables.
  push_env =
    [
      push_enabled: System.get_env("BARKPARK_SYNC_PUSH_ENABLED") in ~w(1 true yes on),
      push_batch_size: System.get_env("BARKPARK_SYNC_PUSH_BATCH_SIZE"),
      push_interval_ms: System.get_env("BARKPARK_SYNC_PUSH_INTERVAL_MS")
    ]
    |> Enum.reject(fn {_k, v} -> is_nil(v) or v == "" end)

  config :barkpark,
         Barkpark.Sync,
         sync_env ++
           [enabled: System.get_env("BARKPARK_SYNC_ENABLED") in ~w(1 true yes on)] ++ push_env
end

# By default, an unset BARKPARK_PLUGINS discovers all plugins and nonempty
# lists include media and indx. BARKPARK_PLUGINS_MODE=exact enables only
# named plugins. An unset list, an empty list or "none" then disables all.
require Logger

case Barkpark.Plugins.EnvConfig.parse(System.get_env("BARKPARK_PLUGINS")) do
  :unset ->
    :ok

  [] ->
    # Charter D24 requires one warning for a valid empty selection so operators
    # can distinguish missing plugin schemas from data loss. At release boot
    # Logger has not started yet and the Erlang :notice level drops info logs.
    if System.get_env("BARKPARK_PLUGINS_MODE") == "exact" do
      Logger.warning(
        "BARKPARK_PLUGINS_MODE=exact selected no plugins — the plugin KILL SWITCH is ACTIVE. " <>
          "/api/schemas will serve core schemas only. Unset both BARKPARK_PLUGINS_MODE " <>
          "and BARKPARK_PLUGINS to restore discovery of all plugins."
      )
    else
      Logger.warning(
        "BARKPARK_PLUGINS is set but empty — the plugin KILL SWITCH is ACTIVE. " <>
          "No plugins will be registered and /api/schemas will serve core schemas " <>
          "only. UNSET BARKPARK_PLUGINS to restore discover-all-from-disk."
      )
    end

    config :barkpark, :plugins, []

  plugins when is_list(plugins) ->
    config :barkpark, :plugins, plugins
end

# Task lease TTL override. The default (config.exs) is 2700 s (45 min), sized
# to real agent work. Operators tune it per-fleet without a rebuild via
# BARKPARK_TASK_LEASE_TTL_SECONDS — a positive integer number of seconds.
# Unset / empty / non-positive / non-integer leaves the compiled default in
# place (the TtlSweeper also falls back to its own default if config is nil).
case System.get_env("BARKPARK_TASK_LEASE_TTL_SECONDS") do
  raw when is_binary(raw) and raw != "" ->
    case Integer.parse(raw) do
      {ttl, ""} when ttl > 0 ->
        config :barkpark, :task_lease_ttl_seconds, ttl

      _ ->
        IO.warn(
          "BARKPARK_TASK_LEASE_TTL_SECONDS=#{inspect(raw)} is not a positive integer — " <>
            "keeping the compiled default"
        )
    end

  _ ->
    :ok
end

# Engagement honesty TTL override (tlv-s6). The default (config.exs) is 900 s
# (15 min) — the lapse lease for the considering/researching thought states.
# Same positive-int-or-warn shape as the work lease above.
case System.get_env("BARKPARK_TASK_ENGAGEMENT_TTL_SECONDS") do
  raw when is_binary(raw) and raw != "" ->
    case Integer.parse(raw) do
      {ttl, ""} when ttl > 0 ->
        config :barkpark, :task_engagement_ttl_seconds, ttl

      _ ->
        IO.warn(
          "BARKPARK_TASK_ENGAGEMENT_TTL_SECONDS=#{inspect(raw)} is not a positive integer — " <>
            "keeping the compiled default"
        )
    end

  _ ->
    :ok
end

# Paper access-log retention override (edit-on-the-link slice 4). The default
# (config.exs) is 90 days. Same positive-int-or-warn shape as the two leases
# above; an operator with a stricter retention policy sets it without a rebuild.
case System.get_env("BARKPARK_PAPER_ACCESS_LOG_TTL_DAYS") do
  raw when is_binary(raw) and raw != "" ->
    case Integer.parse(raw) do
      {days, ""} when days > 0 ->
        config :barkpark, :paper_access_log_ttl_days, days

      _ ->
        IO.warn(
          "BARKPARK_PAPER_ACCESS_LOG_TTL_DAYS=#{inspect(raw)} is not a positive integer — " <>
            "keeping the compiled default"
        )
    end

  _ ->
    :ok
end

# Weekly public-read token rotation (task-eaaf13ab768f34f6). Off unless
# switched on here; see config.exs.
if System.get_env("BARKPARK_PUBLIC_READ_ROTATION") in ~w(1 true yes on) do
  config :barkpark, :public_read_rotation, enabled: true
end

# API token expiry warnings (task-ae4b82ef79867237). Off unless switched on
# here; see config.exs.
if System.get_env("BARKPARK_TOKEN_EXPIRY_WARNINGS") in ~w(1 true yes on) do
  config :barkpark, :token_expiry_warnings, enabled: true
end

# Deleted-payload retention (owner ruling #33). Off unless switched on here;
# the window keeps config.exs's 90 days unless overridden. Same
# positive-int-or-warn shape as the access-log window above.
if System.get_env("BARKPARK_DELETED_PAYLOAD_RETENTION") in ~w(1 true yes on) do
  config :barkpark, :deleted_payload_retention, enabled: true
end

case System.get_env("BARKPARK_DELETED_PAYLOAD_RETENTION_DAYS") do
  raw when is_binary(raw) and raw != "" ->
    case Integer.parse(raw) do
      {days, ""} when days > 0 ->
        config :barkpark, :deleted_payload_retention, days: days

      _ ->
        IO.warn(
          "BARKPARK_DELETED_PAYLOAD_RETENTION_DAYS=#{inspect(raw)} is not a positive integer — " <>
            "keeping the compiled default"
        )
    end

  _ ->
    :ok
end

# Cancelled-schedule retention (task-44cfe871ea0edc30). Off unless switched on
# here; the window keeps config.exs's 30 days unless overridden.
if System.get_env("BARKPARK_CANCELLED_SCHEDULE_RETENTION") in ~w(1 true yes on) do
  config :barkpark, :cancelled_schedule_retention, enabled: true
end

case System.get_env("BARKPARK_CANCELLED_SCHEDULE_RETENTION_DAYS") do
  raw when is_binary(raw) and raw != "" ->
    case Integer.parse(raw) do
      {days, ""} when days > 0 ->
        config :barkpark, :cancelled_schedule_retention, days: days

      _ ->
        IO.warn(
          "BARKPARK_CANCELLED_SCHEDULE_RETENTION_DAYS=#{inspect(raw)} is not a positive integer — " <>
            "keeping the compiled default"
        )
    end

  _ ->
    :ok
end

# Pulse (Shared Storm) public event channels. DEFAULT-OFF: unset/empty/invalid
# env means %{} — every pulse route 404s and nothing on the instance is
# anonymously writable. Value is a JSON object keyed by channel name; see
# Barkpark.Pulse @moduledoc for the per-channel keys. Example:
#   BARKPARK_PULSE_CHANNELS='{"jarl-card":{"fields":{"hue":["int",0,359],
#     "x":["float",0,1],"y":["float",0,1],"mega":["bool"]}}}'
# The fixed monthly price of this box (EUR) — the pulse cost dashboard
# multiplies it by live CPU share for the "what the storm costs" estimate.
with raw when is_binary(raw) and raw != "" <- System.get_env("BARKPARK_HOST_EUR_MONTH"),
     {price, _} <- Float.parse(raw) do
  config :barkpark, :pulse_host_eur_month, price
else
  _ -> :ok
end

with raw when is_binary(raw) and raw != "" <- System.get_env("BARKPARK_PULSE_CHANNELS"),
     {:ok, channels} when is_map(channels) <- Jason.decode(raw) do
  config :barkpark, :pulse_channels, channels
else
  nil -> :ok
  "" -> :ok
  {:error, _} -> IO.warn("BARKPARK_PULSE_CHANNELS is not valid JSON — pulse channels closed")
  _ -> :ok
end

# Scoped-sharing registry (P1a/P1c). Enable via the BARKPARK_SHARES env var.
# Format: "ws/proj/dataset:papers,docs:read;acme/web/staging:media:edit".
# See Barkpark.Sharing.parse/1 for full syntax.
#
# DEFAULT-OFF is paramount: with BARKPARK_SHARES unset/empty, `parse/1` returns
# [], so :shares is set to the harmless empty list AND the Endpoint http binding
# is left exactly as the env file configured it (dev.exs keeps ip: {127,0,0,1}).
#
# P4: `:shares_env` is the STATIC env baseline. The live `:shares` starts equal
# to it and is recomputed post-boot by `Barkpark.Sharing.refresh/0` as
# `shares_env ++ <persisted shares table>`, so a `bp share add` survives a
# restart. We seed `:shares` here too so the registry is correct even before the
# Repo is up (refresh/0 is GUARDED and a no-op until it is).
#
# LAN binding: we deep-merge `ip: {0,0,0,0}` over the existing http config
# (preserving the port) when EITHER at least one env share parses OR
# BARKPARK_SHARE_LAN is truthy. The flag decouples "expose this box on the LAN"
# from "which scopes" — set it to manage shares entirely via `bp share`/Studio
# (the env list may be empty). With neither, the bind is untouched (127.0.0.1 in
# dev). The boot banner in Barkpark.Application logs URLs + a trust warning.
if Code.ensure_loaded?(Barkpark.Sharing) do
  shares = Barkpark.Sharing.parse(System.get_env("BARKPARK_SHARES"))
  config :barkpark, :shares_env, shares
  config :barkpark, :shares, shares

  lan_opt_in? = System.get_env("BARKPARK_SHARE_LAN") in ~w(1 true yes on)

  if shares != [] or lan_opt_in? do
    config :barkpark, BarkparkWeb.Endpoint, http: [ip: {0, 0, 0, 0}]
  end

  # P7: the public host SHARE LINKS advertise (Barkpark.Sharing.share_link_base/0
  # prefers it). Set to a tunnel domain (e.g. https://abc.trycloudflare.com) to
  # share OUTSIDE the LAN with the firewall untouched. Unset → LAN IP / Endpoint
  # url. Pair with the public-share guard so the tunnel host exposes ONLY the
  # read/share surfaces (see docs).
  config :barkpark, :share_host, System.get_env("BARKPARK_SHARE_HOST")
end

# Media blob root override (Personal-Development-Server W1, G1/G2). The blob root
# defaults to api/uploads (config/config.exs); BARKPARK_MEDIA_DIR relocates it at
# runtime so the Personal-Local twin can point it at a portable data dir where
# pulled cloud blobs land beside its Postgres data. `Barkpark.Media.upload_dir/0`
# reads this key at CALL time, so a `barkpark reload` picks it up. Unset ⇒ the
# compiled default, byte-identical to before. Applies in ALL envs (personal-local
# boots :prod), so it lives OUTSIDE the prod guard — same idiom as the media
# webhook/CDN blocks below.
# Indx durable state (`Barkpark.Plugins.Indx.Persistence`, the per-index
# key_maps). The compiled default is `priv/indx_state` — under an OTP release a
# per-version copy that a version bump abandons, under `mix phx.server` a symlink
# into the source tree — and NOTHING set the documented `:dir` override, so prod
# ran on the dev/test default (task-527b519e47669559). BARKPARK_INDX_STATE_DIR
# points it OUTSIDE the build. Unset in :prod ⇒ /var/lib/barkpark/indx-state
# WHEN that parent exists (deploy/instance-deploy.sh creates it), so a
# personal-local :prod boot without the directory keeps the compiled default
# instead of logging :eacces on every save. dev/test: unchanged unless set.
# Applies in ALL envs, same idiom as BARKPARK_MEDIA_DIR below.
indx_state_dir =
  case System.get_env("BARKPARK_INDX_STATE_DIR") do
    dir when is_binary(dir) and dir != "" ->
      Path.expand(dir)

    _ ->
      if config_env() == :prod and File.dir?("/var/lib/barkpark"),
        do: "/var/lib/barkpark/indx-state",
        else: nil
  end

if indx_state_dir do
  config :barkpark, Barkpark.Plugins.Indx.Persistence, dir: indx_state_dir
end

case System.get_env("BARKPARK_MEDIA_DIR") do
  dir when is_binary(dir) and dir != "" ->
    config :barkpark, :media_upload_dir, Path.expand(dir)

  _ ->
    :ok
end

# Media blob STORAGE BACKEND (see `Barkpark.Media.Blobstore`). Unset ⇒ :local,
# byte-identical to before — originals under the media blob root above.
# BARKPARK_MEDIA_STORAGE=s3 moves originals to any S3-compatible bucket
# (Cloudflare R2, AWS S3, MinIO, Backblaze B2, …); local disk becomes a
# regenerable write-through cache (renditions + probe/rendition source blobs),
# so the bucket is the source of truth and the disk can be lost without data
# loss. The five required keys FAIL LOUDLY at boot when the backend is
# selected — a half-configured bucket must not silently fall back to local
# and split the blob set across two stores. Applies in ALL envs (same idiom
# as BARKPARK_MEDIA_DIR above).
case System.get_env("BARKPARK_MEDIA_STORAGE") do
  "s3" ->
    require_s3 = fn name ->
      case System.get_env(name) do
        value when is_binary(value) and value != "" ->
          value

        _ ->
          raise """
          BARKPARK_MEDIA_STORAGE=s3 is set but #{name} is missing.

          The s3 media backend requires:
              BARKPARK_S3_ENDPOINT           e.g. https://<account>.r2.cloudflarestorage.com
              BARKPARK_S3_BUCKET             the bucket name
              BARKPARK_S3_ACCESS_KEY_ID
              BARKPARK_S3_SECRET_ACCESS_KEY
          Optional:
              BARKPARK_S3_REGION             default "auto" (R2); AWS needs a real region
              BARKPARK_S3_KEY_PREFIX         namespace inside the bucket, default ""
              BARKPARK_S3_PRESIGN_TTL        presigned-URL lifetime in seconds, default 3600
              BARKPARK_S3_PUBLIC_BASE_URL    public/CDN origin for unsigned delivery
          """
      end
    end

    config :barkpark, :media_storage,
      backend: :s3,
      s3: [
        endpoint: require_s3.("BARKPARK_S3_ENDPOINT"),
        bucket: require_s3.("BARKPARK_S3_BUCKET"),
        region: System.get_env("BARKPARK_S3_REGION") || "auto",
        access_key_id: require_s3.("BARKPARK_S3_ACCESS_KEY_ID"),
        secret_access_key: require_s3.("BARKPARK_S3_SECRET_ACCESS_KEY"),
        key_prefix: System.get_env("BARKPARK_S3_KEY_PREFIX") || "",
        presign_ttl: String.to_integer(System.get_env("BARKPARK_S3_PRESIGN_TTL") || "3600"),
        public_base_url: System.get_env("BARKPARK_S3_PUBLIC_BASE_URL")
      ]

  _ ->
    :ok
end

# Workspace-bundle export SPILL root (pds W11). The streamed export writes one
# per-table spill file plus the assembled tar here; peak transient disk is
# `tar-so-far + the largest single table`. Relocate it when the default lives
# on a small or memory-backed volume — `Archive.spill_dir/0` REFUSES to run on
# tmpfs/ramfs rather than silently paying the RSS peak the spill removes.
# Unset ⇒ the compiled default (api/tmp/bundle-spill). Applies in ALL envs.
case System.get_env("BARKPARK_BUNDLE_SPILL_DIR") do
  dir when is_binary(dir) and dir != "" ->
    config :barkpark, :bundle_spill_dir, Path.expand(dir)

  _ ->
    :ok
end

# Workspace-bundle IMPORT switch (pds W1, G3). Fail-closed: OFF unless
# BARKPARK_ALLOW_BUNDLE_IMPORT is truthy. `bin/barkpark up` writes =1 into the
# personal-local .env (the free local twin is the intended pull TARGET); a prod
# box that never sets the env keeps import denied. Applies in all envs. The
# import path (pds-w1-merge-import) reads this key with a false default; this is
# the runtime override that flips it on.
if System.get_env("BARKPARK_ALLOW_BUNDLE_IMPORT") in ~w(1 true yes on) do
  config :barkpark, :allow_bundle_import, true
end

# Stricter OIDC ID token checks and subject matching for every connection on
# this instance (`Barkpark.Sso.Oidc`). Off unless truthy; a connection can also
# turn them on with its own `strict_validation` field.
if System.get_env("BARKPARK_OIDC_STRICT_VALIDATION") in ~w(1 true yes on) do
  config :barkpark, :oidc_strict_validation, true
end

# Sign in on Entra's preferred_username (the UPN) when an OIDC ID token has no
# email claim (`Barkpark.Sso.Oidc`). Entra leaves out email for an account with
# no mailbox address. Off unless truthy.
if System.get_env("BARKPARK_OIDC_EMAIL_FROM_UPN") in ~w(1 true yes on) do
  config :barkpark, :oidc_email_from_upn, true
end

# Entra sign-in connected at boot (`Barkpark.Sso.OidcBootstrap`). main.bicep
# sets these with its Entra option; the client secret comes from Key Vault.
# Unset by default. An organization that has a connection is never changed.
if (org = System.get_env("BARKPARK_OIDC_BOOTSTRAP_ORG", "")) != "" do
  config :barkpark, :oidc_bootstrap, %{
    org: org,
    org_name: System.get_env("BARKPARK_OIDC_BOOTSTRAP_ORG_NAME"),
    issuer: System.get_env("BARKPARK_OIDC_BOOTSTRAP_ISSUER"),
    client_id: System.get_env("BARKPARK_OIDC_BOOTSTRAP_CLIENT_ID"),
    client_secret: System.get_env("BARKPARK_OIDC_BOOTSTRAP_CLIENT_SECRET"),
    client_secret_expires_at: System.get_env("BARKPARK_OIDC_BOOTSTRAP_CLIENT_SECRET_EXPIRES_AT"),
    tenant_id: System.get_env("BARKPARK_OIDC_BOOTSTRAP_TENANT_ID"),
    owner_group: System.get_env("BARKPARK_OIDC_BOOTSTRAP_OWNER_GROUP"),
    trust_idp_mfa: System.get_env("BARKPARK_OIDC_BOOTSTRAP_TRUST_IDP_MFA") in ~w(1 true yes on)
  }
end

# Keep an owner through OIDC group mappings (`Barkpark.Sso`). When on, a mapping
# change that maps no group to owner is refused while the org has an owner, and
# a group sync never lowers a workspace's last owner. Off unless truthy.
if System.get_env("BARKPARK_OIDC_KEEP_OWNER") in ~w(1 true yes on) do
  config :barkpark, :oidc_keep_owner, true
end

# The org sign-in policy (allowed_auth_methods, require_mfa) on the doors that
# carry no second factor: API token paste and the Barkpark Cloud handoff
# (`BarkparkWeb.SessionIssuer.policy_refusal/3`). Off unless truthy.
if System.get_env("BARKPARK_SIGN_IN_POLICY_ALL_ROUTES") in ~w(1 true yes on) do
  config :barkpark, :sign_in_policy_all_routes, true
end

# An instance Barkpark Cloud does not manage sets BARKPARK_CLOUD_HANDOFF=off:
# ticket exchange, email login tickets and cloud-user deprovisioning answer 404
# (`Barkpark.Auth.CloudSeat.handoff_enabled?/0`). On unless set to a false value.
if System.get_env("BARKPARK_CLOUD_HANDOFF") in ~w(0 false no off) do
  config :barkpark, :cloud_handoff, false
end

# An instance where accounts come only from SSO sets BARKPARK_SIGNUP=off:
# POST /v1/auth/register answers 403 signup_closed and creates no account
# (`BarkparkWeb.AuthController.register/2`). On unless set to a false value.
if System.get_env("BARKPARK_SIGNUP") in ~w(0 false no off) do
  config :barkpark, :signup, false
end

# Microsoft social login (`Barkpark.Sso.Social.endpoints/1`) uses the `common`
# tenant, which admits any Microsoft account. BARKPARK_MICROSOFT_TENANT names a
# tenant id or domain to admit only that tenant's accounts. Unset = common.
case System.get_env("BARKPARK_MICROSOFT_TENANT", "") |> String.trim() do
  "" ->
    :ok

  tenant ->
    unless Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9.-]*\z/, tenant) do
      raise "BARKPARK_MICROSOFT_TENANT must be a tenant id or domain, got: #{inspect(tenant)}"
    end

    config :barkpark, :microsoft_tenant, tenant
end

# Filing-law HARD tier for an ABSENT `surface` under cloud-console-hardening-epic
# (cch-w28-s4-followup). Fail-open by design: OFF unless the env var is truthy,
# and `Barkpark.Tasks.BirthGuards.surface_declared/6` reads the key with a false
# default at call time. Off = an undeclared surface is warned and allowed
# (`filing law: undeclared surface`); on = refused 422. Flip it only once the
# open epic rows carry a surface — see that guard's header.
if System.get_env("BARKPARK_FILING_LAW_ABSENT_SURFACE_HARD") in ~w(1 true yes on) do
  config :barkpark, :filing_law_absent_surface_hard, true
end

# BARKPARK_OPERATOR_FAIL_CLOSED=1: with both lists unset the operator routes
# refuse every caller instead of falling back to the admin bit. Off by default.
if System.get_env("BARKPARK_OPERATOR_FAIL_CLOSED") in ~w(1 true yes on) do
  config :barkpark, :operator_fail_closed, true
end

# INSTANCE-OPERATOR allowlist (task-c7e2b87f1bbca815). Comma-separated, in ALL
# envs. BARKPARK_OPERATOR_TOKEN_IDS lists `api_tokens.id` values; only a listed
# token id is an operator. Unset/blank => UNSET => legacy behaviour (the `admin`
# bit alone still opens the instance-global route groups) plus a startup warning
# from BarkparkWeb.Plugs.RequirePlatformOperator.warn_if_unset/0. Non-empty =>
# ARMED: allowlist-only, fail closed. Blank entries are dropped, so "a,," is one id.
#
# BARKPARK_OPERATOR_EMAILS is no longer used (#36489); its value is never
# matched. A non-empty one still ARMS the tier (admitting nobody), so it fails
# closed. RequirePlatformOperator.warn_if_legacy_emails/0 logs it once at boot.
#
# BARKPARK_BREAKGLASS_EMAILS: accounts exempt from their org's
# allowed_auth_methods when they sign in with a password plus TOTP or with a
# passkey (`BarkparkWeb.SessionIssuer.auth_method_blocked?/2`). Unset = nobody.
for {env_name, config_key} <- [
      {"BARKPARK_OPERATOR_EMAILS", :operator_emails},
      {"BARKPARK_OPERATOR_TOKEN_IDS", :operator_token_ids},
      {"BARKPARK_BREAKGLASS_EMAILS", :breakglass_emails}
    ] do
  entries =
    System.get_env(env_name, "")
    |> String.split(",")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))

  if entries != [] do
    config :barkpark, config_key, entries
  end
end

# Studio origins the OIDC callback may send a sign-in back to, comma-separated
# (`https://studio.example.com`). Unset: the callback lands in /studio as before
# and a start that names a return_to is refused (task-8bdf1b15305af840).
studio_sso_origins =
  System.get_env("BARKPARK_STUDIO_SSO_ORIGINS", "")
  |> String.split(",")
  |> Enum.map(&String.trim/1)
  |> Enum.reject(&(&1 == ""))

if studio_sso_origins != [], do: config(:barkpark, :studio_sso_origins, studio_sso_origins)

# First owner on a fresh instance (task-2f87e451273f55cc). Unset by default.
# With no users at boot, Barkpark.Accounts.BootstrapOwner seats this email as
# owner of the default workspace; with any user present it does nothing.
if (email = System.get_env("BARKPARK_BOOTSTRAP_OWNER_EMAIL", "")) != "" do
  config :barkpark, :bootstrap_owner_email, email
end

media_signing_secret =
  case System.get_env("MEDIA_SIGNING_SECRET") do
    val when is_binary(val) and val != "" ->
      val

    _ ->
      if config_env() == :prod do
        # Derives from the hoisted, already-validated SECRET_KEY_BASE binding
        # at the top of this file (>= 64 raw bytes or the boot refused).
        Base.encode64(
          :crypto.hash(:sha256, "barkpark-media:" <> secret_key_base),
          padding: false
        )
      end
  end

if is_binary(media_signing_secret) and media_signing_secret != "" do
  config :barkpark, :media_signing_secret, media_signing_secret
end

media_cdn_base =
  case System.get_env("MEDIA_CDN_BASE_URL") do
    val when is_binary(val) and val != "" -> val
    _ -> nil
  end

media_cdn_invalidation =
  case System.get_env("MEDIA_CDN_INVALIDATION_URL") do
    url when is_binary(url) and url != "" ->
      [
        adapter: :http,
        url: url,
        secret: System.get_env("MEDIA_CDN_INVALIDATION_SECRET") || ""
      ]

    _ ->
      [adapter: :noop]
  end

if media_cdn_base do
  config :barkpark, :media_cdn,
    base_url: media_cdn_base,
    invalidation: media_cdn_invalidation
end

media_callback_token =
  case System.get_env("MEDIA_PROCESSING_CALLBACK_TOKEN") do
    val when is_binary(val) and val != "" -> val
    _ -> nil
  end

if media_callback_token do
  config :barkpark, :media_processing_callback_token, media_callback_token
end

media_webhook_url = System.get_env("MEDIA_WEBHOOK_URL")
media_webhook_secret = System.get_env("MEDIA_WEBHOOK_SECRET")

if is_binary(media_webhook_url) and media_webhook_url != "" do
  events =
    case System.get_env("MEDIA_WEBHOOK_EVENTS") do
      nil -> ["media.uploaded", "media.processed", "media.deleted"]
      "" -> ["media.uploaded", "media.processed", "media.deleted"]
      list -> String.split(list, ",", trim: true)
    end

  config :barkpark, :media_webhooks,
    endpoints: [
      %{url: media_webhook_url, secret: media_webhook_secret || "", events: events}
    ]
end

# Transactional mailer (verify-email / password-reset / already-registered — see
# Barkpark.Accounts.UserNotifier). config/config.exs defaults Barkpark.Mailer to
# Swoosh.Adapters.Local — an in-memory mailbox that NEVER delivers — and test.exs
# to Swoosh.Adapters.Test. So without this block a prod box returns HTTP 200 on
# register / request-reset but the email is written to memory and dropped.
#
# Setting SMTP_HOST (+ optional port/creds) flips the adapter to
# Swoosh.Adapters.SMTP via the already-present gen_smtp dep and actually sends.
# When SMTP_HOST is UNSET we configure NOTHING, leaving the compile-time adapter
# intact (Local in dev/prod, Test in test) — zero behaviour change until the relay
# env is provided, so envs that haven't configured a relay are unaffected.
#
# Env-driven only, no secrets in code. Shares the SMTP_* vocabulary with the cloud
# control plane (cloud/config/runtime.exs) so one EnvironmentFile can drive both
# apps behind the same postfix relay. The From identity is NOT set here — it is
# independent of the transport (see the MAIL_FROM_* block below) so an operator
# can set a sender without also declaring a relay.
case System.get_env("SMTP_HOST") do
  relay when is_binary(relay) and relay != "" ->
    smtp_username = System.get_env("SMTP_USERNAME")
    smtp_password = System.get_env("SMTP_PASSWORD")
    smtp_has_auth? = is_binary(smtp_username) and smtp_username != ""

    # VERIFY the relay's TLS cert by default: gen_smtp does NOT verify unless
    # tls_options carries verify: :verify_peer + a trust store + a raised depth,
    # so without this an active MITM could terminate STARTTLS and capture the SMTP
    # credentials. SMTP_VERIFY_PEER=false opts out for the self-hosted postfix
    # sidecar reached over a trusted internal hop; a public third-party relay MUST
    # keep verification on (the default). Mirrors cloud/config/runtime.exs.
    smtp_verify_peer? = System.get_env("SMTP_VERIFY_PEER", "true") != "false"

    smtp_tls_opts =
      if smtp_verify_peer? do
        [
          verify: :verify_peer,
          cacerts: :public_key.cacerts_get(),
          depth: 9,
          customize_hostname_check: [
            match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
          ],
          server_name_indication: String.to_charlist(relay)
        ]
      else
        [verify: :verify_none]
      end

    smtp_base_opts = [
      adapter: Swoosh.Adapters.SMTP,
      relay: relay,
      port: String.to_integer(System.get_env("SMTP_PORT") || "587"),
      ssl: false,
      # Opportunistic STARTTLS — upgrade when the relay advertises it; tls_options
      # above pin verification. :if_available (not :always) keeps a plaintext
      # local-relay hop working when no creds/TLS are configured.
      tls: :if_available,
      tls_options: smtp_tls_opts,
      auth: if(smtp_has_auth?, do: :always, else: :if_available),
      retries: 1
    ]

    smtp_creds_opts =
      if smtp_has_auth?,
        do: [username: smtp_username, password: smtp_password],
        else: []

    config :barkpark, Barkpark.Mailer, smtp_base_opts ++ smtp_creds_opts

  _ ->
    :ok
end

# The transactional From identity (gh-9531). Barkpark.Mailer.from/0 reads
# `config :barkpark, :mail` at CALL time; config.exs holds the historical
# no-reply@barkpark.cloud / "Barkpark" default. It used to be a compile-time
# `@from` module attribute inside each notifier, which a release BUILD freezes —
# so a self-hoster pointing SMTP_HOST at their own relay could not change the
# sender, and most relays reject (or the receiver DMARC-fails) a message whose
# From is not the authenticated sender. Delivery is fire-and-forget through
# Barkpark.TaskSupervisor, so those rejections were invisible: register /
# request-reset still returned 200 and the mail was simply never delivered.
#
# Shares the MAIL_FROM_* vocabulary with the cloud control plane
# (cloud/config/runtime.exs) so one EnvironmentFile drives both apps.
#
# Set only what is PRESENT in the environment: Config deep-merges keyword lists,
# so setting MAIL_FROM_ADDRESS alone leaves the default from_name intact, and
# setting NEITHER leaves config.exs untouched — zero behaviour change for every
# existing deployment. A present-but-malformed value is NOT silently discarded:
# Barkpark.Mailer.from/0 raises on it, and Barkpark.Application.start/2 calls
# from/0 at boot so the node REFUSES rather than emitting a wrong sender.
mail_from_overrides =
  [
    {:from_address, System.get_env("MAIL_FROM_ADDRESS")},
    {:from_name, System.get_env("MAIL_FROM_NAME")}
  ]
  |> Enum.reject(fn {_key, value} -> is_nil(value) end)

if mail_from_overrides != [] do
  config :barkpark, :mail, mail_from_overrides
end

# gh-9531 residual (task-eeabfd9bf3ed8371) — two more DEPLOYMENT values this app
# used to freeze at BUILD time in module attributes:
#
#   * ANTHROPIC_API_URL — the Anthropic-compatible Messages endpoint shared by
#     `Barkpark.Tasks.Judge` and `Barkpark.StudioChat.Titles`. Both modules
#     already config-read their adapter, model and key; only the URL was frozen,
#     so an operator routing through a gateway (LiteLLM, an internal proxy, a
#     Bedrock-style shim) could supply the key and the model and still not reach
#     their own endpoint. One key for both, exactly as `:anthropic_api_key` is
#     already shared.
#   * ONIX_DATASET_HOST — the `host:` half of every ONIX `<RecordReference>`
#     (`Barkpark.Plugins.OnixEdit.Export.dataset_host/0`). No call site passes
#     the `:dataset_host` opt, so a self-hoster exporting to Bokbasen published
#     their own catalogue under OUR namespace — wrong DATA, not wrong config.
#     Changing it re-identifies every record a partner already holds, so set it
#     before the first submission.
#
# Set only what is PRESENT, so an unset environment keeps the historical
# literals and every existing deployment is unchanged. A present-but-malformed
# value is NOT silently discarded: each reader raises, and
# `Barkpark.Application.start/2` resolves all three at boot, so the node REFUSES
# rather than quietly talking to the vendor (or stamping our domain onto someone
# else's books).
if anthropic_api_url = System.get_env("ANTHROPIC_API_URL") do
  config :barkpark, :anthropic_api_url, anthropic_api_url
end

if onix_dataset_host = System.get_env("ONIX_DATASET_HOST") do
  config :barkpark, Barkpark.Plugins.OnixEdit, dataset_host: onix_dataset_host
end

# Trust boundary for x-forwarded-for on every IP-keyed rate bucket
# (Barkpark.RateLimiter.client_ip/1). NOT prod-gated: which fronts sit in front
# of this box is a property of the DEPLOYMENT, not of MIX_ENV, and a self-hoster
# running MIX_ENV=dev behind a relay needs the same knob.
#
# Unset keeps the config.exs default (empty — loopback is trusted
# unconditionally and is never listed here), so a plain self-host needs nothing.
# Set it to the Barkpark Cloud control plane's egress address to let its relayed
# caller IP be believed on the revoke DELETE; unlisted, that relay is
# disbelieved and the whole team shares one bucket keyed on the egress IP.
#
# INDIVIDUAL ADDRESSES ONLY (mirrors cloud/config/runtime.exs TRUSTED_PROXY_PEERS
# and its charter D5 reasoning). A CIDR range re-opens the forgery hole: an
# attacker inside the range has its real appended hop SKIPPED and its forged
# left-hand hop believed. A malformed entry raises at boot rather than silently
# degrading the boundary to a no-op.
if proxies = System.get_env("BARKPARK_TRUSTED_PROXIES") do
  config :barkpark,
         :trusted_proxies,
         proxies
         |> String.split(",")
         |> Enum.map(&String.trim/1)
         |> Enum.reject(&(&1 == ""))
         |> Enum.map(fn proxy ->
           case :inet.parse_address(String.to_charlist(proxy)) do
             {:ok, address} ->
               address

             {:error, _} ->
               raise """
               BARKPARK_TRUSTED_PROXIES contains #{inspect(proxy)}, which is not a valid IP address.
               Expected a comma-separated list of individual addresses, e.g. "203.0.113.7".
               CIDR ranges are NOT supported: trusting a whole range lets any host in it forge
               every client's rate-limit bucket key via X-Forwarded-For.
               """
           end
         end)
end

# ── The Oban JOB pool (jpf-bl-oban-pool-partition) ────────────────────────────
#
# Every Oban job body runs on a second `Barkpark.Repo` instance of this many
# connections, never on the POOL_SIZE pool HTTP uses — see the pool note above
# `repo_opts` below for the measurements and the connection arithmetic, and
# `Barkpark.Repo.job_pool_child_specs/0` for the mechanism. Outside the :prod
# block on purpose: dev gets the same partition (so a local load run measures
# the shape prod runs), and :test gets NONE — the SQL sandbox owns the
# connection there, and a real second pool could not see a test's rows.
#
# OBAN_POOL_SIZE overrides it; "0" disables the partition (every job back on the
# shared pool — the pre-partition shape, kept as the incident escape hatch). A
# malformed value REFUSES BOOT, as BARKPARK_DB_STATEMENT_TIMEOUT does.
if config_env() != :test do
  oban_pool_size =
    case Integer.parse(String.trim(System.get_env("OBAN_POOL_SIZE") || "4")) do
      {n, ""} when n >= 0 ->
        n

      _ ->
        raise """
        OBAN_POOL_SIZE is #{inspect(System.get_env("OBAN_POOL_SIZE"))}, which is not a
        non-negative integer. It is the connection count of the Oban job pool;
        "0" disables the partition. Unset, the default is 4.
        """
    end

  config :barkpark, :oban_pool_size, oban_pool_size
end

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      #{Barkpark.SetupDocs.see(:settings_file)}
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  # Optional Unix-socket Postgres (Barkpark Cloud P4 / Move B): set
  # `DATABASE_SOCKET_DIR=/var/run/postgresql` to talk to a same-box Postgres
  # over a local socket instead of TCP loopback. Shaves a small but real
  # fixed cost off every query — on hosted boxes where Barkpark sits next to
  # its own Postgres, this is the production-recommended path. When unset,
  # the `:url` hostname stays authoritative.
  socket_dir = System.get_env("DATABASE_SOCKET_DIR")

  # Optional TLS to a managed Postgres (Azure Database for PostgreSQL and the
  # like). DATABASE_SSL=verify-full turns on Postgrex's verifying TLS: the server
  # certificate must chain to a trusted CA and match the DATABASE_URL host. The
  # CA is the OS store, or DATABASE_SSL_CA_FILE when set. Unset or "off" adds no
  # :ssl option, so existing boxes connect exactly as before. The job and export
  # pools copy this repo's config, so they use the same setting.
  database_ssl =
    case System.get_env("DATABASE_SSL") do
      v when v in [nil, "", "off"] ->
        nil

      "verify-full" ->
        case System.get_env("DATABASE_SSL_CA_FILE") do
          ca when ca in [nil, ""] ->
            true

          ca ->
            File.regular?(ca) ||
              raise "DATABASE_SSL_CA_FILE is #{inspect(ca)}, which is not a file. " <>
                      Barkpark.SetupDocs.see(:database_tls)

            [cacertfile: ca]
        end

      other ->
        raise """
        DATABASE_SSL is #{inspect(other)}. Expected "verify-full" (verified TLS to
        Postgres) or "off". Unset means no TLS, the default.
        #{Barkpark.SetupDocs.see(:database_tls)}
        """
    end

  # NOTE ON queue_target/queue_interval PARITY WITH api/config/test.exs: that file
  # widens 50ms/1000ms -> 5_000ms/30_000ms under a comment naming this exact error
  # ("connection not available and request was dropped from queue"). Do NOT copy
  # those values here. They fix a DIFFERENT cause: test.exs's contention is a
  # healthy pool of `schedulers_online()*2` (~8) transiently outrun by the async
  # suite's own fan-out, where nothing is actually starved for long and no user is
  # waiting. Guerrilla prod's failures (root-caused live: tooling/grip/ledger/
  # dr-w5-500-class-distinct-requests-2026-08-06.md, birth-fence-500-root-cause-
  # 2026-07-31.md) were a STRUCTURALLY oversubscribed pool: 29 declared Oban queue
  # slots shared this same POOL_SIZE (default 10) with all HTTP traffic on a 2-vCPU
  # box already deep in swap, and individual jobs (EdgeProjector, SSR site builds)
  # have been observed holding a connection 12-38s — well past even a 5s target and
  # past the unconfigured-here Ecto :timeout default (15_000ms). Widening the queue
  # window would not rescue those requests (they still die at :timeout) and would
  # make genuinely-overloaded HTTP requests wait longer before failing, which is
  # worse for callers and adds to swap pressure — it delays and hides the failure
  # rather than fixing it. The charter says so explicitly: "nothing here licenses
  # raising POOL_SIZE on a 2-core box already 1.1 GB into swap" (bp-deploy-
  # reliability-charter.md D75) and "raising POOL_SIZE just moves contention into
  # Postgres — sizing waits for guerrilla-db-probe evidence" (bp-jarl-platform-
  # followups-charter.md D11).
  #
  # ── POOL_SIZE decision (jpf-bl-oban-pool-partition, 2026-09-25) ────────────
  #
  # MEASURED on guerrilla (cp-ops guerrilla-db-probe, run 36119486090,
  # 2026-09-25T09:41Z): POOL_SIZE set nowhere, so this default 10 is live; only
  # the green slot active; max_connections = 100; pg_stat_activity active 1 +
  # idle 13 client backends (+5 background) = 11 app (10 pool + Oban's LISTEN
  # notifier) + 3 other.
  #
  # THE FIX IS A PARTITION, NOT A RAISE. Oban job bodies now run on their own
  # pool (OBAN_POOL_SIZE, default 4, set above this block), so the 29 declared
  # queue slots take ZERO of these 10. A cap could not do it: OSS Oban has no
  # global limit and the queue set has 9 queues, so the smallest possible
  # aggregate is 9 of 10. Measured locally (scripts/mutate-load, 200
  # create+publish rounds x 25, 29 slots of pg_sleep(3 s) jobs holding): shared
  # pool 1/200 and 18/200 rounds landed, the rest 503 pool drops, create p95
  # 9.1-21.0 s; partitioned 200/200 twice, create p95 324-511 ms, 0 pool drops.
  #
  # POOL_SIZE STAYS 10. Headroom exists — a flip holds 2 x (10 + 4 + 1 notifier
  # + 1 transient export pool) + 3 other = 35 of 97 usable (100 - 3 superuser
  # reserved) — but the measured 2026-09-05 500s were HTTP ledger polling on a
  # 2-vCPU box 1 GB into swap, which more web connections would feed, not fix.
  # Pinned by test/config/oban_pool_budget_test.exs; see also
  # `mob-lm-guerrilla-pool-storm`.
  # ── statement_timeout: the SERVER-SIDE bound on ONE statement ──────────────
  #
  # MEASURED on guerrilla 2026-09-01T21:43-21:46Z (task-e2f5ecca0be9a6d1):
  # `statement_timeout` was 0, and SIX `postgres: barkpark barkpark_prod SELECT`
  # backends sat at 4-7 MINUTES elapsed each, 10-14% CPU apiece, on a 2-vCPU
  # box. Nothing stopped them. Every later request's token lookup queued behind
  # them and the AUTH PLUGS raised first: 618 "connection not available and
  # request was dropped from queue" in one hour, from auth.ex verify_token
  # (218), optional_token.ex (186), assign_default_scope.ex (130). 532 `Sent
  # 500` that hour, 0 in each of the four hours before the campaign started.
  #
  # WHY ECTO'S :timeout IS NOT THIS. Ecto's `:timeout` (default 15_000 ms, still
  # unset in `repo_opts` below) is a CLIENT-side deadline: DBConnection stops
  # waiting and raises, but the Postgres BACKEND KEEPS RUNNING — it goes on
  # burning one of the two CPUs and holding its snapshot until it finishes on
  # its own. `statement_timeout` is enforced INSIDE Postgres: it CANCELS the
  # backend, which is the only thing that actually gives the resource back. The
  # two are complementary; the incident is what the missing server-side half
  # looks like.
  #
  # WHY 30s. Well above every healthy measured path on this data (the ready
  # queue's worst measured plan is 13.7 s pre-index and 0.32 s post-index) and
  # far below the 4-7 minutes that produced the incident. On a request-path pool
  # a statement past 30 s is not "slow", it is a defect, and failing it loudly
  # beats holding a pool member hostage. Postgrex sends `:parameters` as
  # STARTUP parameters, so every connection in the pool carries it — HTTP and
  # all 29 Oban queue slots alike. The orchestrator's live stopgap on 2026-09-01
  # (`ALTER ROLE barkpark SET statement_timeout = '60s'`, applied by hand on the
  # box) is superseded by this: same mechanism, in code, at a number chosen from
  # the measurements rather than picked to be safe.
  #
  # THE OPT-OUT for a legitimately-long SINGLE statement is
  # `Barkpark.Repo.set_local_statement_timeout!/1` / `with_statement_timeout/2`
  # (SET LOCAL — dies with its transaction, never leaks back into the pool).
  # The inventory of what needs it lives in that module's @moduledoc.
  #
  # NOT IN config/test.exs (the SQL sandbox owns the connection and every test
  # would inherit a wall it did not ask for) and NOT in config/dev.exs: a local
  # `mix ecto.migrate` running a backfill or a `CREATE INDEX CONCURRENTLY` past
  # 30 s would be CANCELLED, which is a worse first experience than the pool
  # contention dev does not have. Prod's migrations carry their own opt-out —
  # see `Barkpark.Repo`'s @moduledoc and `Barkpark.Release.migrate/0`.
  #
  # BARKPARK_DB_STATEMENT_TIMEOUT overrides the value; "0" disables it outright
  # (the incident escape hatch, so an operator can lift the wall without a
  # deploy). A malformed value REFUSES BOOT rather than silently degrading the
  # bound to nothing, matching how BARKPARK_TRUSTED_PROXIES is treated above.
  statement_timeout =
    case System.get_env("BARKPARK_DB_STATEMENT_TIMEOUT") do
      nil ->
        "30s"

      raw ->
        value = String.trim(raw)

        if Regex.match?(~r/^\d+(us|ms|s|min|h|d)?$/, value) do
          value
        else
          raise """
          BARKPARK_DB_STATEMENT_TIMEOUT is #{inspect(raw)}, which Postgres cannot parse.
          Expected a bare integer, which Postgres reads as MILLISECONDS (e.g. "30000"),
          or an integer with a unit: us | ms | s | min | h | d (e.g. "30s").
          "0" disables the statement timeout entirely.
          Unset, the default is "30s" — see the comment above this raise for why.
          """
        end
    end

  repo_opts = [
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    # The server-side wall (see the block above `statement_timeout =`).
    parameters: [statement_timeout: statement_timeout],
    # For machines with several cores, consider starting multiple pools of `pool_size`
    # pool_count: 4,
    socket_options: maybe_ipv6
  ]

  repo_opts =
    if socket_dir && socket_dir != "" do
      Keyword.put(repo_opts, :socket_dir, socket_dir)
    else
      repo_opts
    end

  repo_opts =
    if database_ssl, do: Keyword.put(repo_opts, :ssl, database_ssl), else: repo_opts

  config :barkpark, Barkpark.Repo, repo_opts

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # It is read and validated ONCE at the top of this file (>= 64 raw bytes or
  # boot refusal); the endpoint config below consumes that hoisted binding.

  host =
    case System.get_env("PHX_HOST") do
      nil ->
        raise """
        environment variable PHX_HOST is missing.

        PHX_HOST must be the public DNS hostname (e.g., api.barkpark.cloud),
        not an IP. Phoenix's Endpoint.check_origin whitelists exactly one
        host+scheme pair; a mismatch returns 403 on /live/websocket and
        silently breaks LiveView (Studio becomes click-dead).

        See docs/ops/studio-nav-bug-2026-04-19.md (task #11) for the incident
        and `make domain-cutover DOMAIN=...` for the remediation workflow.

        #{Barkpark.SetupDocs.see(:host_name)}
        """

      "" ->
        raise """
        environment variable PHX_HOST is empty.
        Set PHX_HOST to the public DNS hostname. See
        docs/ops/studio-nav-bug-2026-04-19.md (task #11).
        #{Barkpark.SetupDocs.see(:host_name)}
        """

      value ->
        value
    end

  scheme = System.get_env("PHX_SCHEME", "http")

  if scheme == "https" and Regex.match?(~r/^\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}$/, host) do
    raise """
    PHX_HOST is a literal IPv4 address (#{host}) but PHX_SCHEME=https.

    Phoenix Endpoint.check_origin will whitelist https://#{host}, but browsers
    reaching the site via a DNS name will send a different Origin header and
    receive 403 on /live/websocket — LiveView (Studio) will silently fail.

    Fix: set PHX_HOST to the DNS hostname served by your TLS terminator
    (Caddy, nginx, Cloudflare, etc.). If you truly need IP-only access, set
    PHX_SCHEME=http and terminate TLS elsewhere.

    See docs/ops/studio-nav-bug-2026-04-19.md (task #11).
    #{Barkpark.SetupDocs.see(:host_name)}
    """
  end

  # LOW-15: mark the user-session cookie Secure when served over HTTPS, so it is
  # never echoed over plaintext HTTP. Driven by PHX_SCHEME — NOT force_ssl
  # (Golden Rule #5: force_ssl 301-loops on the prod-HTTP box). When the box is
  # genuinely HTTP-only (PHX_SCHEME=http) this stays false and the cookie is sent
  # as today; the moment TLS is fronted (PHX_SCHEME=https) it tightens.
  config :barkpark, :session_secure, scheme == "https"
  config :barkpark, :capabilities_base_url, "#{scheme}://#{host}"

  config :barkpark, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  # BARKPARK_RETIRE_SSE_ON_SIGTERM=1 ends this node's SSE streams with the retire
  # frame when the release gets SIGTERM (Barkpark.Realtime.DrainSignal). Off by
  # default.
  config :barkpark,
         :retire_sse_on_sigterm,
         System.get_env("BARKPARK_RETIRE_SSE_ON_SIGTERM") == "1"

  # Phoenix Endpoint.check_origin allowlist. Without an explicit list it
  # whitelists only "#{scheme}://#{host}", which silently blocks the Vercel
  # apex demo and preview URLs (LiveView /live/websocket → 403).
  # cross-link: docs/ops/studio-nav-bug-2026-04-19.md (these origins are load-bearing for Vercel apex)
  # BARKPARK_EXTRA_ORIGINS: CSV of additional allowed origins, per-box. The
  # demo server sets http://<ip> here — operators reach Studio by IP out of
  # habit and a silent websocket 403 click-kills the panes (the journal shows
  # the rejects). Explicit env beats silently widening the default list.
  extra_origins =
    (System.get_env("BARKPARK_EXTRA_ORIGINS") || "")
    |> String.split(",", trim: true)
    |> Enum.map(&String.trim/1)

  # BARKPARK_ALWAYS_ALLOWED_ORIGINS: CSV that, when set, REPLACES the built-in
  # Barkpark Cloud list below, here and in BarkparkWeb.Plugs.DatasetCors. A
  # self-hosted box sets its own front ends (for example https://*.vercel.app
  # or one app's exact origin). Unset keeps today's list.
  always_allowed_origins =
    case System.get_env("BARKPARK_ALWAYS_ALLOWED_ORIGINS") do
      nil ->
        ["https://barkpark.cloud", "https://www.barkpark.cloud", "https://*.vercel.app"]

      csv ->
        origins = csv |> String.split(",", trim: true) |> Enum.map(&String.trim/1)
        config :barkpark, :always_allowed_origins, origins
        origins
    end

  check_origin = ["#{scheme}://#{host}"] ++ always_allowed_origins ++ extra_origins

  # WebAuthn / passkeys: the relying-party id is the public host, and the
  # expected client origin is scheme://host. Derived from PHX_HOST so passkeys
  # bind to the real deployment domain (a passkey registered for one rp_id will
  # not assert against another — this MUST match the browser's origin).
  config :barkpark, :webauthn,
    rp_id: host,
    origin: "#{scheme}://#{host}"

  # PUBLIC url port ≠ internal listen port (PORT). Every prod box fronts the
  # app with a proxy on the scheme-standard port (Caddy 443/80; blue/green
  # listens on 4000/4001) — baking PORT into `url:` made Endpoint.url()
  # "https://host:4000", which broke every absolute-URL consumer: emailed
  # reset/confirm links and the /login cloud deep link (login-brand-ux).
  # PHX_PORT overrides for the rare box whose public port IS nonstandard.
  url_port =
    case System.get_env("PHX_PORT") do
      p when is_binary(p) and p != "" -> String.to_integer(p)
      _ -> if scheme == "https", do: 443, else: 80
    end

  # The address the HTTP listener binds. Unset keeps every interface, IPv6 and
  # IPv4, which every prod box needs behind its proxy. BARKPARK_HTTP_IP narrows
  # it: @barkpark/engine sets 127.0.0.1 so a Barkpark inside an app on a
  # person's machine cannot be reached from the local network. An address that
  # does not parse refuses the boot rather than silently binding everywhere.
  http_ip =
    case System.get_env("BARKPARK_HTTP_IP") do
      value when is_binary(value) and value != "" ->
        case :inet.parse_address(String.to_charlist(value)) do
          {:ok, address} ->
            address

          {:error, _} ->
            raise "BARKPARK_HTTP_IP=#{inspect(value)} is not an IP address. Use an address such as 127.0.0.1 or ::1, or unset it to bind every interface."
        end

      _ ->
        {0, 0, 0, 0, 0, 0, 0, 0}
    end

  config :barkpark, BarkparkWeb.Endpoint,
    url: [host: host, port: url_port, scheme: scheme],
    check_origin: check_origin,
    http: [
      # See https://hexdocs.pm/bandit/Bandit.html#t:options/0 for the options.
      ip: http_ip,
      # task-234799142dfd8559: a blue/green deploy's SIGTERM to the retiring
      # slot (deploy/instance-deploy.sh's `systemctl disable --now`) is a
      # GRACEFUL OTP application stop by default — ThousandIsland (Bandit's
      # transport) stops ACCEPTING new connections immediately but waits up
      # to this bound for connections it already holds to finish naturally,
      # so an ordinary in-flight request completes (2xx) instead of a
      # reset/502. Measured directly (Supervisor.stop/3 on a real,
      # OTP-application-registered Bandit child, not a synthetic signal
      # trap): a 3s-sleeping request survived a graceful stop with this
      # option unset (ThousandIsland's own undocumented-in-our-config
      # default, 15_000ms) and was cut (curl exit 52, empty reply) the
      # instant the bound was set below the request's own duration — the
      # bound is real, not a theory. Pinned here EXPLICITLY, rather than
      # left to ThousandIsland's default, so a future thousand_island bump
      # cannot silently change it out from under us, and so it is one
      # number this config and the slot unit's TimeoutStopSec (see
      # deploy/systemd/barkpark-slot@.service) can both cite. 20s, not
      # ThousandIsland's 15s default: config.exs's :export_pool_size
      # comment documents a 9s COPY hold against its own 15s budget
      # elsewhere in this app, so 15s is already close to a real response
      # duration this app serves; 20s gives that headroom rather than
      # matching it exactly. Long-lived listen/chat/presence SSE streams
      # are NOT covered by this bound at all — they get the explicit,
      # proactive `DrainSignal`/`POST /v1/internal/retire-sse` signal
      # instead (task-2bcada0faa01ebb2), sent well before this slot stops.
      thousand_island_options: [shutdown_timeout: 20_000]
    ],
    secret_key_base: secret_key_base

  # Non-empty is the only requirement — no byte floor: the JWT HMAC accepts
  # any key length, and inventing a floor here would refuse working deployments.
  preview_secret =
    case System.get_env("PREVIEW_JWT_SECRET") do
      val when is_binary(val) and val != "" ->
        val

      _ ->
        raise """
        PREVIEW_JWT_SECRET must be set to a non-empty value.

        Generate one: openssl rand -base64 48 — and set PREVIEW_JWT_SECRET in
        .env (compose) or /opt/barkpark/.env.

        #{Barkpark.SetupDocs.see(:keys)}
        """
    end

  config :barkpark, :preview,
    secret: preview_secret,
    ttl_seconds: String.to_integer(System.get_env("PREVIEW_JWT_TTL_SECONDS") || "600"),
    issuer: "barkpark"

  base_rate_limits = Application.get_env(:barkpark, :rate_limits, [])

  rate_limits =
    base_rate_limits
    |> Keyword.put(
      :read_per_minute,
      String.to_integer(
        System.get_env("BARKPARK_RATE_LIMIT_READ") ||
          Integer.to_string(Keyword.get(base_rate_limits, :read_per_minute, 300))
      )
    )
    |> Keyword.put(
      :write_per_minute,
      String.to_integer(
        System.get_env("BARKPARK_RATE_LIMIT_WRITE") ||
          Integer.to_string(Keyword.get(base_rate_limits, :write_per_minute, 60))
      )
    )
    # Media delivery GETs (/media/files, /media/renditions and mirrors) — their own
    # bucket, apart from the JSON read bucket (task-fe397d8f5f0a2c47).
    |> Keyword.put(
      :delivery_per_minute,
      String.to_integer(
        System.get_env("BARKPARK_RATE_LIMIT_DELIVERY") ||
          Integer.to_string(Keyword.get(base_rate_limits, :delivery_per_minute, 3_000))
      )
    )
    # Browser class (charter D2/D4 Gate A) — SHADOW-FIRST. `_BROWSER` is the
    # budget, `_BROWSER_ENABLED=false` is the kill switch, and
    # `_BROWSER_ENFORCE=true` is the explicit human promotion to refusing. With
    # ENFORCE unset the plug serves 200 and only counts, which is the point.
    |> Keyword.put(
      :browser_per_minute,
      String.to_integer(
        System.get_env("BARKPARK_RATE_LIMIT_BROWSER") ||
          Integer.to_string(Keyword.get(base_rate_limits, :browser_per_minute, 600))
      )
    )
    |> Keyword.put(
      :browser_enabled,
      System.get_env("BARKPARK_RATE_LIMIT_BROWSER_ENABLED") not in ["false", "0"]
    )
    |> Keyword.put(
      :browser_enforce,
      System.get_env("BARKPARK_RATE_LIMIT_BROWSER_ENFORCE") in ["true", "1"]
    )

  # Per-token budgets: "<api_token id>:read=3000:write=120,<id>:read=1200".
  # A token override wins over the class and dataset budgets.
  rate_limits =
    case System.get_env("BARKPARK_RATE_LIMIT_TOKENS") do
      spec when is_binary(spec) and spec != "" ->
        tokens =
          for entry <- String.split(spec, ",", trim: true),
              [id | pairs] = String.split(String.trim(entry), ":"),
              into: %{} do
            budgets =
              for pair <- pairs,
                  [k, v] = String.split(pair, "="),
                  k in ["read", "write"],
                  into: %{} do
                {String.to_existing_atom(k), String.to_integer(v)}
              end

            {id, budgets}
          end

        Keyword.update(rate_limits, :tokens, tokens, &Map.merge(&1 || %{}, tokens))

      _ ->
        rate_limits
    end

  config :barkpark, :rate_limits, rate_limits

  # Quiz room-spawn rails (Barkpark.Quiz.SpawnBudget) — per-hour, per-principal
  # budget on the anonymous host door that starts a GenServer per visitor-
  # supplied pin. Operator-tunable without a rebuild, same pattern as
  # BARKPARK_TICKET_RATE_* below. MODE is the kill switch AND the shadow
  # setting: "enforce" (default) refuses, "shadow" only counts the would-be
  # refusal, "off" consults no bucket at all.
  base_quiz_room_spawn = Application.get_env(:barkpark, :quiz_room_spawn, [])

  quiz_room_spawn =
    base_quiz_room_spawn
    |> then(fn opts ->
      case System.get_env("BARKPARK_QUIZ_ROOM_SPAWN_PER_HOUR") do
        nil -> opts
        raw -> Keyword.put(opts, :per_hour, String.to_integer(raw))
      end
    end)
    |> then(fn opts ->
      # Literal atoms, not String.to_existing_atom/1: runtime.exs is evaluated
      # before the release's own modules are loaded, so the atom this needs may
      # not exist yet.
      case System.get_env("BARKPARK_QUIZ_ROOM_SPAWN_MODE") do
        "enforce" -> Keyword.put(opts, :mode, :enforce)
        "shadow" -> Keyword.put(opts, :mode, :shadow)
        "off" -> Keyword.put(opts, :mode, :off)
        _ -> opts
      end
    end)

  config :barkpark, :quiz_room_spawn, quiz_room_spawn

  # Ticket-key abuse rails (BarkparkWeb.Plugs.TicketRateLimit) — per-hour
  # budgets per key + write class, operator-tunable without a rebuild, same
  # pattern as BARKPARK_RATE_LIMIT_READ/_WRITE above.
  base_ticket_limits = Application.get_env(:barkpark, :ticket_rate_limits, [])

  ticket_rate_limits =
    Enum.reduce(
      [
        create: "BARKPARK_TICKET_RATE_CREATE",
        message: "BARKPARK_TICKET_RATE_MESSAGE",
        attachment: "BARKPARK_TICKET_RATE_ATTACHMENT"
      ],
      base_ticket_limits,
      fn {class, env_var}, acc ->
        case System.get_env(env_var) do
          nil -> acc
          raw -> Keyword.put(acc, class, String.to_integer(raw))
        end
      end
    )

  config :barkpark, :ticket_rate_limits, ticket_rate_limits

  # Anonymous auth-write rails (BarkparkWeb.Plugs.AuthWriteRateLimit) — per-hour
  # per-IP register budget, operator-tunable without a rebuild, same pattern as
  # BARKPARK_TICKET_RATE_* above.
  base_auth_write_limits = Application.get_env(:barkpark, :auth_write_rate_limits, [])

  auth_write_rate_limits =
    case System.get_env("BARKPARK_AUTH_RATE_REGISTER") do
      nil -> base_auth_write_limits
      raw -> Keyword.put(base_auth_write_limits, :register, String.to_integer(raw))
    end

  config :barkpark, :auth_write_rate_limits, auth_write_rate_limits

  if uri = System.get_env("BARKPARK_SCIM_DOCUMENTATION_URI") do
    config :barkpark, :scim_documentation_uri, uri
  end

  if origins = System.get_env("DEFAULT_CORS_ORIGINS") do
    parsed = origins |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
    config :barkpark, :default_cors_origins, parsed
  end

  # Paper-ingest shared secret. When unset, the ingest endpoint rejects every
  # request (RequireIngestToken treats nil as "no token configured" → 401), so
  # the seam is closed by default in prod. PAPERFLOW_INGEST_TOKEN is honored as
  # a legacy fallback so existing prod .env / external producers keep working.
  if ingest_token =
       System.get_env("BARKPARK_INGEST_TOKEN") || System.get_env("PAPERFLOW_INGEST_TOKEN") do
    config :barkpark, :ingest_token, ingest_token
  end

  # Instance self-update checker (Barkpark.SelfUpdate). ON by default in prod
  # — opt out with BARKPARK_SELF_UPDATE_CHECK=off. The BARKPARK_UPSTREAM_*
  # vars override the config.exs upstream defaults; nil/empty values are
  # dropped so the defaults survive. Channel is an explicit whitelist
  # ("tags" | "branch") — never String.to_atom on raw env input.
  self_update_channel =
    case System.get_env("BARKPARK_UPSTREAM_CHANNEL") do
      "tags" -> :tags
      "branch" -> :branch
      _ -> nil
    end

  self_update_env =
    [
      enabled: System.get_env("BARKPARK_SELF_UPDATE_CHECK", "on") != "off",
      repo: System.get_env("BARKPARK_UPSTREAM_REPO"),
      branch: System.get_env("BARKPARK_UPSTREAM_BRANCH"),
      channel: self_update_channel
    ]
    |> Enum.reject(fn {_k, v} -> is_nil(v) or v == "" end)

  config :barkpark, Barkpark.SelfUpdate, self_update_env

  # Instance self-update EXECUTOR (Barkpark.SelfUpdate.Runner). Fail-closed:
  # OFF unless BARKPARK_SELF_UPDATE_APPLY=1 explicitly opts the box in to
  # running scripts/self-update.sh from the admin trigger endpoint.
  # BARKPARK_SELF_UPDATE_CD overrides the working directory (default: the
  # repo root, resolved from the BEAM's cwd — see the Runner moduledoc).
  self_update_runner_env =
    [
      enabled: System.get_env("BARKPARK_SELF_UPDATE_APPLY") == "1",
      cd: System.get_env("BARKPARK_SELF_UPDATE_CD")
    ]
    |> Enum.reject(fn {_k, v} -> is_nil(v) or v == "" end)

  config :barkpark, Barkpark.SelfUpdate.Runner, self_update_runner_env

  # Site-deploy EXECUTOR (Barkpark.Sites.DeployRunner). Fail-closed, and gated
  # SEPARATELY from self-update: a box may accept instance self-updates without
  # accepting site builds (npm runs third-party postinstall code) and vice
  # versa. BARKPARK_SITE_DEPLOY_APPLY=1 is the only way to turn it on.
  # BARKPARK_SITE_DEPLOY_CD overrides the working directory (default: the repo
  # root, resolved from the BEAM's cwd — see the DeployRunner moduledoc).
  site_deploy_runner_env =
    [
      enabled: System.get_env("BARKPARK_SITE_DEPLOY_APPLY") == "1",
      cd: System.get_env("BARKPARK_SITE_DEPLOY_CD")
    ]
    |> Enum.reject(fn {_k, v} -> is_nil(v) or v == "" end)

  config :barkpark, Barkpark.Sites.DeployRunner, site_deploy_runner_env

  # Site SOURCE PROVISIONER (Barkpark.Sites.Provisioner) — materializes a shipped
  # starter template into `<sites_dir>/<slug>/src` before BUILD (charter D33/D34,
  # search-template D7). BARKPARK_SITES_DIR MUST match what site-deploy.sh
  # resolves (same default `/opt/barkpark/sites`) or the template lands where the
  # engine won't look. Each shipped starter has its OWN template-dir env override
  # (default: the repo's `templates/<slug>`): BARKPARK_SITE_TEMPLATE_DIR
  # (astro-starter), BARKPARK_NODE_TEMPLATE_DIR (next-starter),
  # BARKPARK_SEARCH_TEMPLATE_DIR (search-starter),
  # BARKPARK_ASTRO_SEARCH_TEMPLATE_DIR (astro-search-starter). All unset ⇒ the
  # module's defaults. New starters insert their override directly below the
  # sites_dir line (scaffy add-site-template).
  site_provisioner_env =
    [
      sites_dir: System.get_env("BARKPARK_SITES_DIR"),
      template_dir: System.get_env("BARKPARK_SITE_TEMPLATE_DIR"),
      node_template_dir: System.get_env("BARKPARK_NODE_TEMPLATE_DIR"),
      search_template_dir: System.get_env("BARKPARK_SEARCH_TEMPLATE_DIR"),
      astro_search_template_dir: System.get_env("BARKPARK_ASTRO_SEARCH_TEMPLATE_DIR")
    ]
    |> Enum.reject(fn {_k, v} -> is_nil(v) or v == "" end)

  config :barkpark, Barkpark.Sites.Provisioner, site_provisioner_env

  # ## SSL Support — TLS terminates UPSTREAM, not in Phoenix
  #
  # Barkpark does not hold a certificate. A reverse proxy (Caddy in prod, the
  # platform edge on the Cloud hosts) terminates TLS and forwards plain HTTP to
  # the app, so the endpoint has no `https:` listener and MUST NOT try to force
  # one. HTTPS-awareness in this file is driven by PHX_SCHEME — see the
  # `:session_secure` / `:capabilities_base_url` block earlier — and HSTS is
  # emitted by the proxy (docs/ops/adding-a-domain.md), never by Plug.SSL.
  #
  # ### Do NOT set `force_ssl` (CLAUDE.md Golden Rule #5 / Past Mistake #5)
  #
  # Stock Phoenix boilerplate recommends enabling `force_ssl` with `hsts` in
  # config/prod.exs. That recommendation is wrong for this deployment and it
  # already caused a real outage. Behind a terminating proxy Phoenix only ever
  # sees `http` on the wire, so `force_ssl` 301-redirects the request to https,
  # the proxy re-forwards it as http, and it redirects again — an infinite loop
  # in which every API call returned empty. Turning on `hsts` without a
  # `rewrite_on` is the worst form of it: the loop is guaranteed, and the HSTS
  # header pins browsers to https for a year while the loop is live. That form
  # is deliberately absent from api/config/prod.exs, and a test enforces it —
  # test/barkpark/config_force_ssl_guard_test.exs fails if it reappears in
  # config/**, comment included, because a comment is what taught it here.
  #
  # If TLS ever terminates at the app tier, the only safe form is the one
  # api/config/prod.exs already carries commented out — it trusts the proxy's
  # X-Forwarded-Proto so a proxied request is not mistaken for plaintext:
  #
  #     config :barkpark, BarkparkWeb.Endpoint,
  #       force_ssl: [rewrite_on: [:x_forwarded_proto]]
  #
  # ### If the app tier ever does terminate TLS
  #
  # Add the `https` key to the endpoint config (port 443, `cipher_suite:
  # :strong` for modern clients only or `:compatible` for wider support, plus
  # `keyfile`/`certfile` as absolute paths or paths relative to priv). Options:
  # https://hexdocs.pm/plug/Plug.SSL.html#configure/1 — and only then revisit
  # the `rewrite_on` form above.
end

# Canonical value-shape writes (owner rulings #42/#43/#44): default OFF in
# config.exs. The owner turns them on per box once its consumers read both
# shapes (Gyldendal's site first). `Barkpark.Content.CanonicalShapes`.
case System.get_env("BARKPARK_CANONICAL_SHAPE_WRITES") do
  v when v in ["1", "true", "on"] -> config :barkpark, canonical_shape_writes: true
  v when v in ["0", "false", "off"] -> config :barkpark, canonical_shape_writes: false
  _ -> :ok
end

# Ephemeral dev database override (CREATE-quickstart smoke, agent-onramps D24).
# `config/dev.exs` hardcodes the dev Repo to `barkpark_dev`; DATABASE_URL is only
# honored under :prod (above). The CREATE-quickstart smoke boots a THROWAWAY
# clean-profile server to prove the fresh-user AUTH+CREATE arc and drops its DB on
# exit — it must NEVER reuse (and drop) a developer's real `barkpark_dev`. When
# `BARKPARK_DEV_DATABASE` is set, point the dev Repo at that ephemeral database;
# unset (the default for every normal `mix phx.server` / `mix test`) leaves
# `barkpark_dev` untouched. Additive and dev-scoped: no other env is affected.
if config_env() == :dev do
  case System.get_env("BARKPARK_DEV_DATABASE") do
    db when is_binary(db) and db != "" ->
      config :barkpark, Barkpark.Repo, database: db

    _ ->
      :ok
  end
end

# MUTATE-PATH SCHEMA VALIDATION — the per-dataset ENFORCE opt-in
# (task-41a740fd6701ec28). See `Barkpark.Content.Validation`'s moduledoc for the
# ruling and the migration story. Unset (the default everywhere) leaves the
# compile-time `enforce_datasets: []` in place, so EVERY dataset advises and no
# write is refused on schema grounds. Set to a comma-separated list of dataset
# slugs to opt those datasets into 422 refusal, or to "all" for every dataset.
#
#   BARKPARK_SCHEMA_ENFORCE_DATASETS=production,staging
#
# Runtime, not compile-time, and deliberately: an operator opts a dataset in
# (or backs it out again, if a clean-up run was optimistic) with a restart
# rather than a deploy.
case System.get_env("BARKPARK_SCHEMA_ENFORCE_DATASETS") do
  "all" ->
    config :barkpark, Barkpark.Content.Validation, enforce_datasets: :all

  value when is_binary(value) and value != "" ->
    slugs =
      value
      |> String.split(",", trim: true)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    config :barkpark, Barkpark.Content.Validation, enforce_datasets: slugs

  _ ->
    :ok
end

# PER-DOCUMENT SIZE CAP (owner ruling #39, task-923e630674853500). Every save
# copies the whole document into history and the event log, so one document is
# capped: 10 MB of JSON-encoded title + content by default
# (`Barkpark.Content.DocumentSize`). Raise or lower it per box with a restart:
#
#   BARKPARK_MAX_DOCUMENT_BYTES=20000000
case System.get_env("BARKPARK_MAX_DOCUMENT_BYTES") do
  value when is_binary(value) and value != "" ->
    config :barkpark, :max_document_bytes, String.to_integer(String.trim(value))

  _ ->
    :ok
end
