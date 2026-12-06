defmodule Barkpark.Plugins.Grip.Rerun do
  @moduledoc """
  The `rerun` grammar, server-side: a fail-closed screen plus the authority
  ladder, over the ONE literal shell command that re-derives a `type:fact`.

  ## Why this exists at all, and what it is a copy OF

  Grip's grammar ships as Node — `tooling/grip/level.mjs` (the ladder) and
  `tooling/grip/screen.mjs` (the fail-closed screen). Neither can run on the
  write's stack: `before_publish` hooks fire SYNCHRONOUSLY inside
  `Barkpark.Content.Lifecycle.publish_document/5`, and shelling out to `node`
  from a lifecycle hook would put a process spawn (and a `node` binary the
  release does not ship) between an author and every publish. So the ladder is
  re-expressed here, in Elixir, as the gate the SERVER can actually run.

  That makes this module a deliberate second implementation of a rule that has
  a first one. Two things keep the fork honest:

    1. **The ladder is ported whole.** Quote masking, segment walking, the
       parseability floor, the mention-immunity rule, the `bp scaffy`
       carve-out, the generated-artifact list and `check_ceiling/2` are
       transcribed from `level.mjs`, not re-invented — including the
       comments that say WHY a rule is shaped the way it is, because those
       are the parts a re-invention gets wrong.
    2. **The screen is STRICTER than `screen.mjs` wherever one command can
       carry another.** Nothing here ever executes anything — this screen is
       an ADMISSION test ("is this string a re-derivable command at all?") —
       but an admitted `rerun` is exactly what a later reader copies into a
       shell, so a second command hidden inside it is a second command run
       by whoever trusts the ledger. Concretely:

         * every head admitted here is also on `screen.mjs`'s allowlist,
           except `ssh` (see "The gap");
         * every construct `screen.mjs` refuses as "one command turning into
           another" is refused here too: `;`, a lone `&` (and `|&`, `&>`),
           any newline or control byte, `$( )`, backticks, `<( )`, `>( )`,
           input redirection and here-docs/here-strings, subshells;
         * and, FAIL-CLOSED, everything a plain tokenizer is unsure of: any
           `$` outside single quotes (no expansion is evaluated), any
           backslash escape, a quote opening or closing mid-word, a `#`
           comment, `!`, brace groups/expansion, a glob in the command
           position or inside a flag, any environment prefix, and the
           builtins and wrappers that run another command (`eval`,
           `source`, `.`, `exec`, `xargs`, `env`, `sudo`, `timeout`, …);
         * and every admitted tool carries an OPTION ALLOWLIST: an option
           not on its read list — an unknown flag, an abbreviation, a
           cluster with an unlisted letter — is refused, never evaluated.
           Four review rounds each found a flag that ran a program; the
           list is the answer to that, not one more flag rule.

       `&&`, `||` and `|` are SPLIT, and every segment is screened on its
       own; the level of a compound is the strongest of its segments and of
       every substitution body inside it.

  ## The ladder (`/papers/survey-once-build-forever`, charter D1/D2)

      L1  running system     — ssh to a host, curl/wget to a non-loopback host
      L2  origin/main        — git show <remote-ref>:<path>, gh api, bp/gh
      L3  local checkout     — local read, scoped grep, local test, loopback curl
      L4  generated artifact — a read whose target is a known emitted path
      L5  charters / docs    — never derived here; the ladder keeps the slot
      L6  no command         — or a shape the grammar cannot classify

  The derived level is a **CEILING** (D2): a claim ABOVE it is a LEVEL-SKIP and
  is refused, naming both levels; equal or below is accepted, because an author
  may always honestly under-claim.

  `evidence` is **L6 by construction**: nothing in this module ever reads it.
  A prose-scanning extractor was built first in the Node layer and refuted at
  L1/L2 precision 0.67 over 60 hand-labelled real strings — it stamped L1 on a
  string that began "OPEN — requires a run against the deployed build". Markers
  fire on MENTION; this grammar levels only the INVOCATION.

  ## The two doors, and why they disagree about a missing command

  `derive_level/1` keeps grip's D3 exactly: an unclassifiable or absent command
  DEMOTES to L6, it never rejects — the honest path stays the cheap one.

  `screen/1` is the PUBLISH wall and refuses a blank `rerun` outright
  (`NO-RERUN`). That is not a contradiction of D3: D3 governs what a command
  DERIVES, and this governs what may be PUBLISHED. It is the same split the two
  shipped exemplars already make — `Barkpark.Plugins.Tasks.portable_brief_gate/1`
  lets a brief-less task SAVE and refuses to PUBLISH it, and
  `Barkpark.Plugins.Bulldocs.reject_hollow_paper_publish/1` does the same for a
  hollow paper. Draft authoring stays permissive; publication is the wall.

  ## The gap (report it, do not paper over it)

  Known divergences and bounds, stated rather than discovered later:

    * WRITE flags are refused as well as exec ones (`sort -o`, `uniq IN OUT`,
      `tree -o`/`-R`, curl's `-o`/`-O`/`--trace`/`-w %output{}` and request
      bodies), because what the ledger stores is copied out by readers the
      Node layer never sees.
    * Filesystem STATE is out of reach of any string screen: `cd repo && git
      status` runs whatever `core.fsmonitor` that repository's config names.
      The screen bounds what the command says, not what is already on disk.
    * `ssh` is admitted (the Node layer refuses it outright at its host
      bound), because an L1 fact is re-derived by reading a running host.
      What the remote shell will run is screened as a command of its own —
      the same rules, one level deep, against a small remote read allowlist —
      and `-o` takes only inert option names, so `ProxyCommand`,
      `LocalCommand`, `-F` and `-I` are refused.
    * `L5` is never derived, exactly as in `level.mjs` — reading a doc locally
      is mechanically L3. A fact may still CLAIM L5; being below every derived
      rung except L6, such a claim can never be a level-skip.

  Pure: no process, no filesystem, no clock, no `Repo`.
  """

  # ─── the ladder ─────────────────────────────────────────────────────────

  @levels %{"L1" => 1, "L2" => 2, "L3" => 3, "L4" => 4, "L5" => 5, "L6" => 6}
  @ladder "L1 L2 L3 L4 L5 L6"

  # ─── head vocabularies (transcribed from level.mjs) ─────────────────────

  # Local readers / scoped search / local runs — the L3 family. `cd`, `for` and
  # `env` are deliberately ABSENT: a navigation or looping wrapper is not a
  # read, and filing one at L3 would make `cd /opt && curl https://prod/health`
  # derive the LOCAL CHECKOUT's authority for a command that provably reaches
  # production. Compounds are handled by walking the segments instead.
  @l3_heads ~w(
    cat head tail less more sed awk cut sort uniq
    wc ls stat file diff jq grep rg ag find
    node go mix npm pnpm yarn make elixir python
    python3 bash sh zsh git tree shasum md5 openssl
  )

  # Strip leading env assignments (`FOO=bar cmd`) and harmless prefix wrappers
  # so `timeout 10 grep …` still levels on `grep`.
  @prefix_wrappers ~w(timeout time env nice xargs sudo)

  # Shell keywords that can OPEN a segment once a compound is split on `;`.
  # They are NOT L3 heads — they classify nothing on their own.
  @segment_keywords ~w(do then else elif !)

  # Heads that MOVE but never READ. A segment headed by one of these
  # contributes NO level at all; the compound's authority comes from its
  # siblings.
  @navigation_heads ~w(cd pushd popd for while until if case done fi esac export set source .)

  # `bp` and `gh` are REMOTE-API clients, not local tools. Filing either at L3
  # "local checkout" would be a two-level SKIP that labels volatile remote
  # state as checkout-stable; filing them at L1 would be a promotion they have
  # not earned. They sit where `gh api` already sat: L2.
  @remote_api_heads ~w(bp gh)

  # Only reader-shaped heads can reach L4 — `node design/emit.mjs` REGENERATES
  # an artifact (a local run, L3), it does not read one.
  @reader_heads ~w(cat head tail less more jq grep rg sed awk wc diff)

  # Heads a real invocation may plausibly start with. Deliberately MODEST —
  # this is the allowlist that SUPPRESSES a prose demotion, so every entry is a
  # chance to miss prose.
  @known_heads @l3_heads ++
                 @prefix_wrappers ++
                 @navigation_heads ++
                 @remote_api_heads ++
                 ~w(
                   curl wget ssh scp rsync npx echo printf cp mv
                   rm ln mkdir touch chmod chown tar kill pgrep
                   pkill systemctl psql dig docker sleep date which
                   command type test true false tee tr base64 xxd
                   uptime df du ps claude defaults open diskutil pip
                   pip3 cargo gofmt prettier eslint tsc vitest jest
                 )

  # THE SCREEN'S ALLOWLIST. Fail-closed: a segment whose head is not here is
  # refused, never admitted-with-a-warning. Narrower than @known_heads on
  # purpose — @known_heads exists to suppress a PROSE demotion and therefore
  # names writers (`rm`, `mkdir`, `systemctl`) so that a real destructive
  # command is not mistaken for prose; those must not be admitted as the
  # re-derivation of a fact.
  #
  # Every entry is also on screen.mjs's ALLOWED_HEADS, except `ssh`. What is
  # NOT here, and why: interpreters and wrappers (`sh`, `bash`, `zsh`, `node`,
  # `python`, `elixir`, `awk`, `make`, `xargs`, `sudo`, `env`, `timeout`,
  # `time`, `nice`) each run a program the screen never reads — `bash -c '…'`,
  # `awk 'BEGIN{system("…")}'`, `xargs sh`, `sudo …`; loop and conditional
  # keywords need `;` and carry an arbitrary body; `less`/`more` run `!cmd`;
  # `openssl -engine` loads a shared object.
  @admitted_heads ~w(
    cat head tail cut sort uniq wc ls stat file diff jq grep rg ag find tree
    sed git gh bp go mix npm pnpm curl ssh cd
  )

  # What the REMOTE shell of an admitted `ssh` may run: the local read heads
  # (never `ssh` again — one hop is screened, a second is not) plus the
  # running-system reads an L1 fact is made of. Each has its own guard below.
  @remote_only ~w(uptime df free ps hostname uname whoami id systemctl journalctl docker)
  @remote_heads @remote_only ++ (@admitted_heads -- ~w(ssh cd))

  # Environment-assignment prefixes are refused outright, wherever they sit:
  # a prefix like GIT_PAGER=, PAGER=, NODE_OPTIONS=, CC= or PATH= changes WHICH
  # PROGRAM the admitted head runs, and no list of "inert" names has held up.

  # ─── shapes ─────────────────────────────────────────────────────────────


  # `git show` against a REMOTE ref is an L2 read of what the remote holds.
  # `git show HEAD:…` or a local branch reads the local object store — L3.
  @git_show_remote ~r{\bgit\s+(?:(?:-C\s+\S+|--no-pager|-P)\s+)*show\s+(?:['"]?)(?:refs/remotes/|origin/|upstream/)\S*:}
  @gh_api ~r/\bgh\s+api\b/

  # Loopback hosts a curl can hit without leaving the laptop. A loopback curl
  # reads the LOCAL running dev system — a property of the checkout, so L3.
  @loopback_host ~r/^(localhost|127(\.\d{1,3}){3}|0\.0\.0\.0|::1)$/i

  # scheme://host[:port]. The host alternation takes a BRACKETED IPv6 literal
  # FIRST: a naive `[^/\s:'"]+` stops at the first colon and captures a bare
  # `[` from `http://[::1]:4000`, which fails the loopback test and FALSELY
  # PROMOTES a local dev-server read to L1.
  @url_token ~r{\b[a-z][a-z0-9+.-]*://(\[[0-9A-Fa-f:.]+\]|[^/\s:'"]+)}i

  # Every UNQUOTED control operator that ends one command and starts another.
  # The lone `&` was missing: `cat a & curl https://prod/x` levelled on `cat`
  # alone (L3, not L1), and the screen only ever saw the `cat`. Split runs on
  # a mask in which file-descriptor dups (`2>&1`) are already blanked, so the
  # `&` of a dup is never read as a separator.
  @segment_operator ~r/\|\||&&|;;|;|\|&|\||&|\n|\r/
  @fd_dup_any ~r/\d*[<>]&(?:\d+|-)(?=$|[\s|&;)])/

  # The value-taking `bp` global flags, mirrored from internal/cli/globals.go's
  # `valueFlags` map (the arity AUTHORITY). The subcommand anchor must skip the
  # VALUE each consumes, not just the flag.
  @scaffy_anchor_value_globals ~w(
    -s --server --token -w --workspace -p --project
    -d --dataset -o --output --limit --offset --manifest
  )
  @local_scaffy_verbs ~w(validate fmt run remove discover)

  # --- the parseability floor -------------------------------------------
  # A grammar that inspects a head token never asks whether the string PARSES,
  # so any prose containing a blessed token inherits that token's authority.
  # A recipe that cannot be re-run is not a recipe. BIASED TOWARD DEMOTING: a
  # false positive costs an L6 demotion (the safe error direction, D3); a false
  # negative promotes unrunnable prose, which is the failure this exists to stop.
  @placeholder_angle ~r/<[^<>()\s][^<>()\n]{0,78}[^<>()\s]>|<[^<>()\s]>/
  @placeholder_bracket ~r/\[--/
  @elision ~r/(^|\s)(\.\.\.|…)(\s|$)/u
  @slash_joined_head ~r{^[A-Za-z][A-Za-z-]*/[A-Za-z][A-Za-z-]*(/[A-Za-z][A-Za-z-]*)*$}
  @slash_joined_numbers ~r{(^|\s)\d+(/\d+)+(\s|$)}
  # A BACKSLASH-ESCAPED paren is not a group — `find . \( -name a -o -name b \)`
  # is a literal argument, and reading it as prose floored a good `find` L3→L6.
  @paren_group ~r/(^|[^$\w\\\\])\(([^()\n]{0,240})\)/

  # --- generated-artifact paths (L4) ------------------------------------
  # DERIVED FROM THE EMITTERS, NOT GUESSED (level.mjs's census of
  # design/emit.mjs's whole-file emits plus every writeFileSync under tooling/).
  # A MARKER-SPLICED file (root.html.heex, globals.css, …) is deliberately
  # ABSENT: it is mostly hand-authored, and levelling it L4 would DEFLATE an
  # honest source read — the mirror-image bug of the inflation this list stops.
  @generated_artifact_patterns [
    ~r{(^|/)docs/openapi\.json$},
    ~r{\.golden\.json$},
    ~r{(^|/)[^/\s]*_gen\.go$},
    ~r{(^|/)[^/\s]*_gen\.ex$},
    ~r{(^|/)[^/\s]*\.gen\.ts$},
    ~r{(^|/)tooling/[^/\s]+/[^/\s]+-report\.(?:json|html|csv)$},
    ~r{(^|/)tooling/blast-radius/(?:index|last-impact|verdict-cache)\.json$},
    ~r{(^|/)tooling/symbol-graph/symbols\.json$},
    ~r{(^|/)tooling/map/manifest\.json$},
    ~r{(^|/)tooling/file-importance/(?:file-signals|file-batches)\.json$},
    ~r{(^|/)tooling/file-importance/importance-chart\.(?:csv|html)$},
    ~r{(^|/)tooling/consistency/verdict-cache\.json$},
    ~r{(^|/)tooling/fit/scoring-config\.json$},
    ~r{(^|/)tooling/research-coverage/research-ledger\.json$},
    ~r{(^|/)tooling/barkpark-sync/(?:nodes\.json|codebase-graph\.html)$},
    ~r{(^|/)tooling/concept-map/boundary-baseline\.json$},
    ~r{(^|/)tooling/[^/\s]+/(?:batches|review-batches|results|dossiers)/[^/\s]+\.json$},
    ~r{(^|/)tooling/[^/\s]+/(?:batch-count|review-count|issues-stale|taxonomy-input)\.txt$}
  ]

  # --- write shapes the screen refuses ----------------------------------
  @fd_dup ~r/\d?>&\d+(?=$|[\s|&;)])/
  @discard_redirect ~r{>>?\s*/dev/(null|stderr|stdout)(?=$|[\s|&;)])}

  # ─── public API ─────────────────────────────────────────────────────────

  @typedoc "A rung of the authority ladder."
  @type level :: String.t()

  @doc """
  The fail-closed publish screen over a `rerun` string.

  Returns `:ok`, or `{:error, message}` naming ONE of five refusal codes:

    * `NO-RERUN` — absent, non-string, or blank. A fact with no command is not
      re-derivable, and publishing it would put an unfalsifiable row in the
      ledger.
    * `NOT-A-COMMAND` — the parseability floor fired: the string carries a
      template slot (`<rev>`, `[--force]`), an elision (`…`), a slash-joined
      shorthand (`gh pr view 1/2/3`), a prose segment, or an unterminated
      quote or substitution.
    * `HIDDEN-COMMAND` — the string could run a command the screen did not
      inspect: a substitution, a separator other than `&&`/`||`/`|`, a
      parameter expansion, a comment, a newline, or an exec-shaped flag of an
      admitted head. Deny by default: the screen refuses what it cannot
      bound rather than guessing what the shell will make of it.
    * `NOT-ALLOWLISTED` — a segment's head, sub-verb or environment prefix is
      not on the read allowlist. Fail-closed: an unrecognised head is
      REFUSED, never admitted.
    * `WRITE-SHAPED` — an unquoted output redirection to something other than
      `/dev/null` (a file-descriptor dup like `2>&1` is not a write).
  """
  @spec screen(term()) :: :ok | {:error, String.t()}
  def screen(rerun) do
    command = if is_binary(rerun), do: String.trim(rerun), else: ""

    if command == "" do
      {:error,
       "NO-RERUN: a fact must carry ONE literal shell command in `rerun` that " <>
         "re-derives it — a fact with no command cannot be re-derived, and its " <>
         "level would be L6 by construction"}
    else
      screen_command(command, :local)
    end
  end

  @doc """
  Derive the authority level of a `rerun` command string.

  PURE over the command alone. It never receives — and must never be handed —
  the evidence prose, the claim, or any narrative field. Unknown shapes DEMOTE
  to `"L6"` (D3); nothing here raises on honest input.

  A COMPOUND IS WALKED, NOT SNIFFED AT THE HEAD. Every unquoted segment is
  levelled on its own and the STRONGEST wins, because the derived level is a
  CEILING on what the compound could have observed: `cd /opt && curl
  https://prod/health` reaches production, and `curl https://prod/x | jq .`
  must not be demoted to L3 by its pipe consumer. What keeps strongest-wins
  from becoming a promotion engine is the parseability floor, which runs first.
  """
  @spec derive_level(term()) :: level()
  def derive_level(rerun) when is_binary(rerun) do
    command = String.trim(rerun)

    cond do
      command == "" ->
        "L6"

      true ->
        %{mask: mask, bodies: bodies} = lex(command)

        if looks_like_prose?(command, mask) do
          "L6"
        else
          # A substitution body is a command that RUNS: `cat $(curl
          # https://prod/x)` reads production whatever its outer head says.
          # Each body is levelled as a command of its own, and the strongest
          # of the outer walk and every body wins.
          bodies
          |> Enum.map(fn {offset, len} -> derive_level(binary_part(command, offset, len)) end)
          |> Enum.reduce(walk_levels(command, mask), &strongest_rung/2)
        end
    end
  end

  def derive_level(_), do: "L6"

  @doc """
  The derived level is a CEILING. A claim ABOVE it (numerically lower rank —
  higher authority) is a LEVEL-SKIP and is REJECTED, naming both levels. Equal
  or below is accepted: an author may honestly under-claim.
  """
  @spec check_ceiling(term(), term()) :: :ok | {:error, String.t()}
  def check_ceiling(claimed, derived) do
    claimed_rank = rank(claimed)
    derived_rank = rank(derived)

    cond do
      is_nil(claimed_rank) ->
        {:error,
         "UNKNOWN-LEVEL: claimed level #{inspect(claimed)} is not on the ladder #{@ladder}"}

      is_nil(derived_rank) ->
        {:error,
         "UNKNOWN-LEVEL: derived level #{inspect(derived)} is not on the ladder #{@ladder}"}

      claimed_rank < derived_rank ->
        {:error,
         "LEVEL-SKIP: claimed #{claimed} above derived #{derived} — the rerun " <>
           "command re-derives this fact at #{derived}; a #{claimed} claim needs " <>
           "a #{claimed}-shaped command"}

      true ->
        :ok
    end
  end

  @doc """
  `true` when the string is prose rather than a runnable command. Exported so a
  caller can EXPLAIN a demotion rather than merely apply it.
  """
  @spec looks_like_prose?(String.t(), String.t() | nil) :: boolean()
  def looks_like_prose?(command, mask \\ nil) do
    mask = mask || lex(command).mask

    cond do
      Regex.match?(@placeholder_angle, mask) -> true
      Regex.match?(@placeholder_bracket, mask) -> true
      Regex.match?(@elision, mask) -> true
      Regex.match?(@slash_joined_numbers, mask) -> true
      parenthetical_is_prose?(mask) -> true
      true -> Enum.any?(split_segments(command, mask), &segment_reads_as_prose?/1)
    end
  end

  @doc "The ladder, as a rung => rank map. Callers compare by rank, never by string arithmetic."
  @spec levels() :: %{String.t() => pos_integer()}
  def levels, do: @levels

  # ─── screen internals ───────────────────────────────────────────────────

  # ORDER: parse, then the prose floor, then everything that could hide a
  # second command, then the heads, then writes. The prose floor runs before
  # the hidden-command scan only so a template slot like `<path>` keeps its
  # own, more useful name (NOT-A-COMMAND) instead of reading as a redirect;
  # either way it is refused.
  defp screen_command(command, where) do
    %{mask: mask, status: status} = lex(command)

    cond do
      status != :ok ->
        not_a_command(command, "an unterminated quote or substitution")

      looks_like_prose?(command, mask) ->
        not_a_command(command, "template slot, elision, or prose")

      reason = hidden_command_reason(command, mask) ->
        hidden(command, reason)

      true ->
        screen_segments(command, mask, where)
    end
  end

  defp not_a_command(command, why) do
    {:error,
     "NOT-A-COMMAND: #{inspect(command)} does not parse as one runnable " <>
       "shell command (#{why}) — a recipe that cannot be re-run is not a recipe"}
  end

  defp hidden(command, reason) do
    {:error,
     "HIDDEN-COMMAND: #{inspect(command)} carries #{reason} — the screen " <>
       "refuses any shape that could run a command it did not inspect"}
  end

  defp screen_segments(command, mask, where) do
    result =
      command
      |> split_segments(mask)
      |> Enum.find_value(fn {raw, _seg_mask} -> screen_segment(raw, where) end)

    cond do
      result != nil ->
        result

      write_redirect?(mask) ->
        {:error,
         "WRITE-SHAPED: #{inspect(command)} redirects output to a file — a " <>
           "rerun command re-derives a fact, it does not produce one"}

      true ->
        :ok
    end
  end

  # Every construct below turns one command string into more than one
  # command, or into a command the screen cannot read. Scanned on the MASK,
  # in which single-quoted content is inert and a double-quoted span keeps
  # ONLY the bytes sh still expands there (`$`, backticks) — so `grep -n
  # "$(id)" .` is caught and `grep -n '$(id)' .` is data.
  #
  # Control bytes are read from the RAW string: a newline inside quotes is
  # data to sh, but one rerun is one line, and a backslash-newline is a
  # continuation the mask would otherwise blank.
  @control_byte ~r/[\x00-\x08\x0a-\x1f\x7f]/

  @hidden_shapes [
    {~r/\$\(|`/, "a command substitution ($( ) or backticks)"},
    {~r/[<>]\(/, "a process substitution (<( ) or >( ))"},
    {~r/\$\{/, "a braced parameter expansion (${…} — bash runs `${ cmd; }`)"},
    {~r/\$\[/, "an arithmetic expansion ($[…] can index into a command)"},
    {~r/\$/, "a `$` outside single quotes (no expansion is evaluated; quote a literal $)"},
    {~r/\\/, "a backslash escape outside single quotes (the plain tokenizer does not model it)"},
    {~r/!/, "an unquoted ! (history expansion rewrites the line in an interactive shell)"},
    {~r/\$[A-Za-z_0-9@*#?$!-]/, "a parameter expansion ($NAME expands to text never screened)"},
    {~r/\$['"]/, "$'…' or $\"…\" quoting (its escapes can spell any byte)"},
    {~r/;/, "a `;` command separator"},
    {~r/</, "an input redirection, here-document or here-string"},
    {~r/[(){}]/, "a subshell, group or brace expansion"},
    {~r/(^|[\s|&])#/, "a `#` comment (it can swallow a quote and expose the next line)"},
    {~r/[*?\[]/, "an unquoted glob (the local shell expands it to file names first)"},
    {~r/(^|\s)~/, "an unquoted ~ (the local shell expands it to a home directory first)"}
  ]

  defp hidden_command_reason(command, mask) do
    cond do
      Regex.match?(@control_byte, command) ->
        "a newline or control character (one rerun is one line)"

      odd_quoting?(command) ->
        "a quote that opens or closes mid-word (only a plain spelling is read)"

      why = first_hidden_shape(mask) ->
        why

      true ->
        lone_ampersand(mask)
    end
  end

  defp first_hidden_shape(mask) do
    Enum.find_value(@hidden_shapes, fn {re, why} -> if Regex.match?(re, mask), do: why end)
  end

  # A `&` that is neither half of `&&` nor part of a descriptor dup: a
  # background job (`cat a & rm -rf b`), `|&`, or `&>`.
  defp lone_ampersand(mask) do
    rest = mask |> String.replace(@fd_dup_any, "") |> String.replace("&&", "")
    if String.contains?(rest, "&"), do: "a lone `&` (a background job runs a second command)"
  end

  defp write_redirect?(mask) do
    mask
    |> String.replace(@fd_dup, "")
    |> String.replace(@discard_redirect, "")
    |> String.contains?(">")
  end

  # Builtins and wrappers whose job is to run ANOTHER command.
  @runs_another ~w(
    eval source . exec xargs env command builtin nohup sudo doas timeout time nice
    setsid chroot su
  )

  # ONE segment, as argv after the shell's own quote removal. Every rule
  # reads that argv — the words the program will actually receive — so
  # `fi''nd . -ex''ec …` is `find . -exec …` here exactly as it is to sh.
  defp screen_segment(raw, where) do
    words =
      raw
      |> String.replace(@fd_dup_any, "")
      |> shell_words()
      |> Enum.drop_while(&(&1 == "!"))

    case words do
      [] ->
        nil

      [head | args] ->
        allowed = if where == :remote, do: @remote_heads, else: @admitted_heads

        cond do
          Regex.match?(~r/^[A-Za-z_][A-Za-z0-9_]*=/, head) ->
            exec_shaped("an environment prefix (#{head}) changes what the head runs")

          head in @runs_another ->
            exec_shaped("`#{head}` runs a command the screen does not read")

          Regex.match?(~r/[*?\[]/, head) ->
            exec_shaped("a glob in the command position expands to an unknown program")

          String.contains?(head, "/") ->
            not_allowlisted(
              "the head #{inspect(head)} is a path — a path-headed command runs " <>
                "whatever file sits there, not the allowlisted tool"
            )

          head not in allowed ->
            not_allowlisted(
              "the segment headed by #{inspect(head)} is not on the read allowlist — " <>
                "the screen is fail-closed, so a head it cannot classify as a read is refused"
            )

          true ->
            options_reason(head, args) || head_rule(head, args, where)
        end
    end
  end

  # A quote that opens mid-word (`fi''nd`, `-ex''ec`) or closes into more word
  # is a spelling only a full shell model can read; the plain tokenizer
  # refuses it. A quote may open at a word start or right after `=`
  # (`--format='%H'`), and must close at a word end.
  defp odd_quoting?(command), do: odd_quote(String.to_charlist(command), nil, ?\s)

  defp odd_quote([], _quote, _prev), do: false

  defp odd_quote([q | rest], nil, prev) when q in [?', ?"] do
    if prev in [?\s, ?\t, ?=, ?|, ?&], do: odd_quote(rest, q, q), else: true
  end

  defp odd_quote([q | rest], q, _prev), do: quote_closed(rest)
  defp odd_quote([c | rest], quote, _prev), do: odd_quote(rest, quote, c)

  defp quote_closed([]), do: false
  defp quote_closed([c | _] = rest) when c in [?\s, ?\t, ?|, ?&], do: odd_quote(rest, nil, ?\s)
  defp quote_closed(_), do: true

  defp not_allowlisted(why), do: {:error, "NOT-ALLOWLISTED: #{why}"}

  defp exec_shaped(why) do
    {:error,
     "HIDDEN-COMMAND: #{why} — the screen refuses any shape that could run a " <>
       "command it did not inspect"}
  end


  # ─── option allowlists: an option not listed for its tool is REFUSED ────
  #
  # Four review rounds each found a high by teaching the screen one more way
  # a flag can hide a program or a write. That is the design signal: proving
  # a command safe by modelling every tool's option parser keeps leaking. So
  # each admitted tool names the options a READ uses, and anything else —
  # an unknown flag, an abbreviation, a cluster with an unlisted letter — is
  # refused without trying to work out what it does. Only exact long names
  # match; a value-taking short letter takes the rest of its cluster or the
  # next word, exactly as getopt does.
  #
  # One line per (tool, field); a tool may span several lines. Fields:
  # short = boolean letters, value = value-taking letters, long = boolean long
  # options, longval = long options taking a value. Kept as text so the list
  # reads as a table.
  @option_table """
    cat | short | AbeEnstTuv
    cat | long | --number --number-nonblank --show-all --show-ends --show-tabs --squeeze-blank
    head | short | qv
    head | value | nc
    head | long | --quiet --silent --verbose
    head | longval | --lines --bytes
    tail | short | qv
    tail | value | nc
    tail | long | --quiet --silent --verbose
    tail | longval | --lines --bytes
    cut | short | sn
    cut | value | dfcb
    cut | long | --only-delimited --complement
    cut | longval | --delimiter --fields --characters --bytes --output-delimiter
    sort | short | bdfghiMnrRsuVzcC
    sort | value | kt
    sort | long | --numeric-sort --reverse --unique --general-numeric-sort --human-numeric-sort
    sort | long | --version-sort --ignore-case --stable --check --zero-terminated
    sort | long | --ignore-leading-blanks --dictionary-order --month-sort --random-sort
    sort | longval | --key --field-separator
    uniq | short | cdDiuz
    uniq | value | fsw
    uniq | long | --count --repeated --ignore-case --unique --zero-terminated
    uniq | longval | --skip-fields --skip-chars --check-chars
    wc | short | clmwL
    wc | long | --bytes --lines --chars --words --max-line-length
    ls | short | 1aAbBcCdfFghHiklLmnNopqQrRsStuUvxX
    ls | long | --all --almost-all --human-readable --group-directories-first --full-time
    ls | long | --classify --directory --recursive --reverse
    ls | longval | --sort --time --color --time-style
    stat | short | LtxsrqnF
    stat | value | cf
    stat | long | --dereference --terse --file-system
    stat | longval | --format --printf
    file | short | biLhknNrs
    file | long | --brief --mime --mime-type --mime-encoding --dereference --no-dereference
    file | long | --keep-going
    diff | short | abBcdiNqrstTuwyEZp
    diff | value | UCx
    diff | long | --brief --recursive --ignore-all-space --ignore-space-change
    diff | long | --ignore-blank-lines --ignore-case --new-file --side-by-side --text
    diff | long | --report-identical-files --strip-trailing-cr --suppress-common-lines --unified
    diff | long | --context --minimal --expand-tabs
    diff | longval | --color --label --exclude
    jq | short | rjcnseSCMaR
    jq | long | --raw-output --join-output --compact-output --null-input --slurp --exit-status
    jq | long | --sort-keys --color-output --monochrome-output --ascii-output --raw-input --tab
    jq | long | --seq
    jq | longval | --indent
    grep | short | abcEFGhHiIlLnoqrRsuvVwxyzZPU
    grep | value | efmABCdD
    grep | long | --count --files-with-matches --files-without-match --ignore-case
    grep | long | --invert-match --line-number --recursive --dereference-recursive --word-regexp
    grep | long | --line-regexp --fixed-strings --extended-regexp --basic-regexp --perl-regexp
    grep | long | --only-matching --quiet --silent --no-filename --with-filename --null --text
    grep | long | --byte-offset --no-messages --null-data
    grep | longval | --include --exclude --exclude-dir --max-count --after-context
    grep | longval | --before-context --context --color --colour --binary-files --regexp --file
    grep | longval | --directories --devices
    rg | short | iSsnNlcvwxFUuHhPqL0o
    rg | value | egtTmABCMjr
    rg | long | --files --files-with-matches --files-without-match --count --count-matches
    rg | long | --ignore-case --smart-case --case-sensitive --fixed-strings --word-regexp
    rg | long | --line-regexp --line-number --no-line-number --hidden --no-ignore
    rg | long | --no-ignore-vcs --json --vimgrep --only-matching --multiline --follow --heading
    rg | long | --no-heading --trim --invert-match --pcre2 --no-messages --null --with-filename
    rg | long | --no-filename --quiet --stats
    rg | longval | --type --type-not --glob --iglob --max-count --context --after-context
    rg | longval | --before-context --max-depth --sort --sortr --color --regexp --max-columns
    rg | longval | --threads --max-filesize --replace
    ag | short | iswvlLcQfuUtSHn
    ag | value | GABCm
    ag | long | --ignore-case --literal --word-regexp --files-with-matches
    ag | long | --files-without-matches --count --hidden --skip-vcs-ignores --unrestricted
    ag | long | --smart-case --case-sensitive --nocolor --nogroup --noheading --vimgrep --follow
    ag | longval | --depth --ignore --context --after --before --file-search-regex --max-count
    tree | short | adfilsphugDFqNCnJx
    tree | value | LPI
    tree | long | --noreport --dirsfirst --du --prune --gitignore
    tree | longval | --charset --filelimit --sort
    cd | none |
    curl | short | sSfiILkv46gGNn
    curl | value | HAumwXerbxoyY
    curl | long | --silent --show-error --fail --fail-with-body --include --head --location
    curl | long | --insecure --verbose --compressed --globoff --http1.1 --http2 --http3
    curl | long | --no-progress-meter --ipv4 --ipv6 --no-buffer --get --netrc --location-trusted
    curl | long | --raw --no-keepalive --path-as-is
    curl | longval | --header --user-agent --user --max-time --connect-timeout --retry
    curl | longval | --retry-delay --retry-max-time --write-out --request --referer --range
    curl | longval | --cookie --output --url --proxy --connect-to --resolve --limit-rate
    curl | longval | --max-filesize --speed-time --speed-limit
    gh | short | ci
    gh | value | RqLsSBHtXpA
    gh | long | --comments --include --paginate --silent --verbose --log --log-failed
    gh | long | --exit-status
    gh | longval | --json --jq --template --repo --limit --state --search --author --label
    gh | longval | --base --head --job --workflow --branch --status --hostname --method --header
    gh | longval | --cache --event --user --assignee --app --created --commit --sort --order
    gh | longval | --owner --language --visibility --topic --attempt
    bp | value | osdwp
    bp | long | --json --all --help
    bp | longval | --limit --offset --match --status --dataset --workspace --project --server
    bp | longval | --type --fields --sort --order
    npm | short | aglp
    npm | long | --json --all --long --parseable --global --no-color
    npm | longval | --depth --omit --include
    pnpm | short | rgPD
    pnpm | long | --json --long --recursive --dev --prod --global
    pnpm | longval | --depth
    mix test | long | --trace --failed --stale --warnings-as-errors --color --no-color
    mix test | longval | --only --exclude --include --seed --max-failures --timeout --slowest
    mix test | longval | --repeat-until-failure
    git log | short | pi
    git log | value | nSG
    git log | long | --oneline --graph --decorate --stat --shortstat --name-only --name-status
    git log | long | --patch --abbrev-commit --no-merges --merges --first-parent --reverse --all
    git log | long | --follow --numstat --no-color
    git log | longval | --max-count --since --until --after --before --author --committer --grep
    git log | longval | --format --pretty --date --decorate
    git show | short | sp
    git show | long | --stat --name-only --name-status --oneline --no-patch --patch
    git show | long | --abbrev-commit --numstat --shortstat --no-color
    git show | longval | --format --pretty --date
    git diff | short | wMR
    git diff | value | U
    git diff | long | --stat --name-only --name-status --cached --staged --numstat --shortstat
    git diff | long | --ignore-all-space --exit-code --quiet --check --word-diff --no-color
    git diff | long | --minimal
    git diff | longval | --unified --diff-filter --color
    git status | short | sbu
    git status | long | --short --branch --porcelain --ignored
    git status | longval | --porcelain --untracked-files
    git grep | short | nilcwEFPhHIvo
    git grep | value | e
    git grep | long | --count --name-only --cached --line-number --ignore-case --word-regexp
    git grep | long | --extended-regexp --fixed-strings --invert-match --only-matching
    git ls-files | short | cmodisz
    git ls-files | long | --cached --modified --others --deleted --ignored --exclude-standard
    git ls-files | long | --stage --error-unmatch
    git ls-tree | short | rdtlz
    git ls-tree | long | --name-only --full-tree --long
    git rev-parse | short | q
    git rev-parse | long | --abbrev-ref --short --verify --show-toplevel --git-dir
    git rev-parse | long | --is-inside-work-tree --symbolic-full-name --quiet
    git rev-parse | longval | --short
    git rev-list | short | n
    git rev-list | long | --count --all --left-right --merges --no-merges --first-parent
    git rev-list | long | --reverse
    git rev-list | longval | --max-count --since --until
    git cat-file | short | tspe
    git blame | short | wMCesl
    git blame | value | L
    git blame | long | --porcelain --line-porcelain
    git describe | long | --tags --always --long --exact-match --dirty
    git describe | longval | --abbrev
    git shortlog | short | snec
    git shortlog | long | --summary --numbered --email
    git shortlog | longval | --since --until
    git merge-base | long | --is-ancestor --all --fork-point
    git name-rev | long | --name-only --tags
    git for-each-ref | long | --contains --merged
    git for-each-ref | longval | --format --sort --count --points-at
    git show-ref | short | sq
    git show-ref | long | --heads --tags --verify --hash
    git count-objects | short | vH
    git whatchanged | short | p
    git whatchanged | value | n
    git whatchanged | long | --oneline --stat --no-merges --reverse
    git whatchanged | longval | --max-count --since --until --author --format --pretty
    git check-ignore | short | vnq
    git check-ignore | long | --no-index --verbose --quiet
    uptime | short | ps
    df | short | hHkiTPlam
    df | long | --human-readable --inodes --print-type --local --all
    free | short | hmgbktwl
    free | long | --human --mega --giga --total --wide
    ps | short | aeuxfwlHjAcrT
    ps | value | opU
    ps | long | --forest --no-headers
    ps | longval | --sort --format
    hostname | none |
    uname | short | asnrvmpio
    whoami | none |
    id | short | ugnGrZ
    systemctl | short | alq
    systemctl | value | pnot
    systemctl | long | --no-pager --all --full --plain --no-legend --failed
    systemctl | longval | --type --state --property --lines --output
    journalctl | short | xrqkb
    journalctl | value | unpoSU
    journalctl | long | --no-pager --reverse --quiet --all --utc --no-hostname --merge
    journalctl | longval | --unit --lines --since --until --priority --output --identifier
    journalctl | longval | --grep --user-unit --field
    docker | short | aqs
    docker | value | fn
    docker | long | --all --quiet --no-trunc --size --timestamps --details
    docker | longval | --format --filter --tail --since --until --type --last
  """

  @options @option_table
           |> String.split("\n", trim: true)
           |> Enum.reduce(%{}, fn line, acc ->
             [key, field, list] = line |> String.split("|") |> Enum.map(&String.trim/1)
             {b, v, bl, vl} = Map.get(acc, key, {"", "", [], []})

             entry =
               case field do
                 "short" -> {b <> list, v, bl, vl}
                 "value" -> {b, v <> list, bl, vl}
                 "long" -> {b, v, bl ++ String.split(list), vl}
                 "longval" -> {b, v, bl, vl ++ String.split(list)}
                 "none" -> {b, v, bl, vl}
               end

             Map.put(acc, key, entry)
           end)

  # Go flags are single-dash long names (`-run`, `-count=1`), one list per verb.
  @go_test_bools ~w(v short race cover benchmem failfast json)
  @go_test_values ~w(
    run count timeout tags bench benchtime p cpu parallel list skip vet covermode
    coverpkg mod shuffle
  )
  @go_options %{
    "test" => {@go_test_bools, @go_test_values},
    "vet" => {~w(json v), ~w(tags mod)},
    "list" => {~w(m json deps test versions u e find retracted), ~w(f tags mod)},
    "version" => {~w(m v json), []},
    "env" => {~w(json), []},
    "doc" => {~w(all short src u c cmd), []}
  }

  # find's predicates, read-only ones only (no -exec, -delete, -fprint, -ok).
  @find_bool ~w(
    -empty -print -print0 -prune -not -o -a -and -or -follow -L -P -H -xdev
    -true -false -readable -writable -executable -depth -ls
  )
  @find_parens ["(", ")"]
  @find_value ~w(
    -name -iname -path -ipath -type -maxdepth -mindepth -newer -mtime -mmin
    -atime -amin -ctime -cmin -size -regex -iregex -perm -user -group -lname -links
    -samefile -wholename -iwholename
  )

  # Heads with their own complete parsers (sed's flag list, ssh's option walk).
  @own_parser ~w(sed ssh)

  defp options_reason(head, args) do
    cond do
      head in @own_parser -> nil
      head == "find" -> find_options(args)
      head == "go" -> go_options(args)
      true -> head |> option_key(args) |> generic_options()
    end
  end

  defp option_key("git", args), do: git_option_key(args)
  defp option_key("mix", ["test" | rest]), do: {"mix test", rest}
  defp option_key(head, ["-" <> _ | _] = args) when head in ~w(npm pnpm gh), do: {head, args}
  defp option_key(head, [_verb | rest]) when head in ~w(npm pnpm gh), do: {head, rest}
  defp option_key(head, args), do: {head, args}

  defp git_option_key(["-C", _dir | rest]), do: git_option_key(rest)

  defp git_option_key([flag | rest]) when flag in ~w(--no-pager -P --no-optional-locks),
    do: git_option_key(rest)

  defp git_option_key([verb | rest]), do: {"git " <> verb, rest}
  defp git_option_key([]), do: {"git", []}

  defp generic_options({key, args}) do
    case Map.fetch(@options, key) do
      {:ok, spec} -> walk_options(args, spec, key)
      # No list means no option is known safe: only plain operands pass.
      :error -> walk_options(args, {"", "", [], []}, key)
    end
  end

  defp walk_options([], _spec, _key), do: nil
  defp walk_options(["--" | _], _spec, _key), do: nil
  defp walk_options(["-" | rest], spec, key), do: walk_options(rest, spec, key)

  defp walk_options(["--" <> _ = word | rest], {_, _, bools, values} = spec, key) do
    {name, inline} = split_long(word)

    cond do
      inline == nil and name in bools -> walk_options(rest, spec, key)
      inline != nil and name in values -> walk_options(rest, spec, key)
      # A long VALUE is read only in its `=` spelling: an option whose argument
      # is optional (`diff --color`) never takes the next word, so treating it
      # as the value would hide that word from the walk.
      inline == nil and name in values -> unknown_option(key, word <> " (write it as #{name}=VALUE)")
      true -> unknown_option(key, word)
    end
  end

  defp walk_options(["-" <> cluster = word | rest], spec, key) do
    if numeric_count?(key, cluster) do
      walk_options(rest, spec, key)
    else
      walk_cluster(String.graphemes(cluster), rest, spec, key, word)
    end
  end

  defp walk_options([_operand | rest], spec, key), do: walk_options(rest, spec, key)

  defp walk_cluster([], rest, spec, key, _word), do: walk_options(rest, spec, key)

  defp walk_cluster([letter | more], rest, {bools, values, _, _} = spec, key, word) do
    cond do
      String.contains?(bools, letter) ->
        walk_cluster(more, rest, spec, key, word)

      String.contains?(values, letter) and more != [] and key == "tree" ->
        unknown_option(key, word)

      String.contains?(values, letter) and more == [] ->
        walk_options(Enum.drop(rest, 1), spec, key)

      String.contains?(values, letter) ->
        walk_options(rest, spec, key)

      true ->
        unknown_option(key, word)
    end
  end

  # `head -5`, `grep -3`, `git log -10`: a bare count.
  defp numeric_count?(key, cluster),
    do: key in ["head", "tail", "grep", "git log"] and Regex.match?(~r/^\d+$/, cluster)

  defp unknown_option(key, word) do
    exec_shaped(
      "#{key} option #{inspect(word)} is not on that tool's read list — " <>
        "unknown options are refused, not evaluated"
    )
  end

  defp go_options([verb | args]) do
    case Map.fetch(@go_options, verb) do
      {:ok, {bools, values}} -> walk_go(args, bools, values, verb)
      :error -> nil
    end
  end

  defp go_options([]), do: nil

  defp walk_go([], _bools, _values, _verb), do: nil
  defp walk_go(["--" | _], _bools, _values, _verb), do: nil

  defp walk_go(["-" <> _ = word | rest], bools, values, verb) do
    name = go_flag_name(word)
    inline? = String.contains?(word, "=")

    cond do
      name in bools -> walk_go(rest, bools, values, verb)
      name in values and inline? -> walk_go(rest, bools, values, verb)
      name in values -> walk_go(Enum.drop(rest, 1), bools, values, verb)
      true -> unknown_option("go " <> verb, word)
    end
  end

  defp walk_go([_operand | rest], bools, values, verb), do: walk_go(rest, bools, values, verb)

  defp find_options([]), do: nil

  defp find_options([word | rest]) do
    cond do
      word in @find_bool or word in @find_parens -> find_options(rest)
      word in @find_value -> find_options(Enum.drop(rest, 1))
      String.starts_with?(word, "-") -> unknown_option("find", word)
      true -> find_options(rest)
    end
  end

  # ─── per-head rules: the flags and verbs that run ANOTHER program ───────

  # Long options are matched on ANY unambiguous abbreviation: GNU getopt_long
  # (sort, sed, ag) and git's parse-options both accept `--compress-prog=sh`
  # for `--compress-program=sh` and `--open=cmd` for `--open-files-in-pager`.
  defp long_flag?(word, flags) do
    case Regex.run(~r/^(--[^=]+)/, word) do
      [_, name] when byte_size(name) >= 3 -> Enum.any?(flags, &String.starts_with?(&1, name))
      _ -> false
    end
  end

  defp any_long_flag?(args, flags), do: Enum.find(args, &long_flag?(&1, flags))

  # A short-option cluster (`-sK`, `-lO<cmd>`) whose leading letters carry any
  # of `letters`.
  defp short_cluster?(word, letters) do
    case Regex.run(~r/^-([A-Za-z]+)/, word) do
      [_, cluster] -> Enum.any?(String.graphemes(cluster), &(&1 in letters))
      _ -> false
    end
  end

  @find_exec ~w(-exec -execdir -ok -okdir -delete -fprint -fprint0 -fprintf -fls)
  @rg_exec ~w(--pre --hostname-bin --pager)
  @curl_exec ~w(--config --engine)
  @pnpm_verbs ~w(ls list why outdated)
  @systemctl_verbs ~w(
    is-active is-enabled is-failed status show list-units list-timers cat
  )
  @docker_verbs ~w(ps logs inspect images version info)
  @journalctl_writes ~w(
    --vacuum-size --vacuum-time --vacuum-files --rotate --flush
    --relinquish-var --setup-keys --update-catalog --sync --cursor-file
    --smart-relinquish-var
  )

  defp head_rule("file", args, _where) do
    if Enum.any?(args, &(long_flag?(&1, ~w(--compile)) or short_cluster?(&1, ["C"]))) do
      not_allowlisted("file -C compiles a magic file to disk")
    end
  end

  defp head_rule("find", args, _where) do
    case Enum.find(args, &(&1 in @find_exec)) do
      nil -> nil
      flag -> exec_shaped("find #{flag} runs a command or writes a file")
    end
  end

  defp head_rule("rg", args, _where) do
    if flag = any_long_flag?(args, @rg_exec) do
      exec_shaped("rg #{flag} runs an arbitrary command")
    end
  end

  defp head_rule("ag", args, _where) do
    if flag = any_long_flag?(args, ~w(--pager)) do
      exec_shaped("ag #{flag} runs an arbitrary command")
    end
  end

  defp head_rule("sort", args, _where) do
    cond do
      flag = any_long_flag?(args, ~w(--compress-program)) ->
        exec_shaped("sort #{flag} runs an arbitrary program on every spill")

      Enum.any?(args, &(long_flag?(&1, ~w(--output)) or leading_letter?(&1, "o", ~w(k t S T)))) ->
        write_shaped("sort -o writes its output to a file")

      true ->
        nil
    end
  end

  defp head_rule("tree", args, _where) do
    if Enum.any?(args, &(long_flag?(&1, ~w(--output)) or tree_write_cluster?(&1))) do
      write_shaped("tree -o / -R writes files")
    end
  end

  defp head_rule("uniq", args, _where) do
    if length(uniq_operands(args)) > 1, do: write_shaped("uniq's 2nd operand is an OUTPUT file")
  end

  defp head_rule("curl", args, _where) do
    if Enum.any?(args, &(long_flag?(&1, @curl_exec) or short_cluster?(&1, ["K"]))) do
      exec_shaped("curl -K/--config/--engine reads options or loads code unseen")
    else
      curl_write_reason(args)
    end
  end

  defp head_rule("sed", args, _where), do: sed_rule(args, [], false)
  defp head_rule("git", args, _where), do: git_rule(args)
  defp head_rule("gh", args, _where), do: gh_rule(args)
  defp head_rule("bp", args, _where), do: bp_rule(args)
  defp head_rule("go", args, _where), do: go_rule(args)
  defp head_rule("mix", args, _where), do: mix_rule(args)
  defp head_rule("npm", args, _where), do: npm_rule(args)
  defp head_rule("pnpm", args, _where), do: verb_rule("pnpm", args, @pnpm_verbs)
  defp head_rule("ssh", args, where), do: ssh_rule(args, where)
  defp head_rule("systemctl", args, :remote), do: verb_rule("systemctl", args, @systemctl_verbs)
  defp head_rule("docker", args, :remote), do: verb_rule("docker", args, @docker_verbs)

  defp head_rule("journalctl", args, :remote) do
    if flag = any_long_flag?(args, @journalctl_writes) do
      not_allowlisted("journalctl #{flag} rewrites the journal")
    end
  end

  defp head_rule("hostname", [_ | _], :remote) do
    not_allowlisted("`hostname` with an argument SETS the hostname")
  end

  defp head_rule(_head, _args, _where), do: nil

  # ─── writes (mirrored from screen.mjs) ──────────────────────────────────

  defp write_shaped(why) do
    {:error, "WRITE-SHAPED: #{why} — a rerun command re-derives a fact, it does not produce one"}
  end

  # `letter` appears in a short cluster BEFORE any value-taking letter
  # (whose value is the rest of the cluster): `-uo f` writes, `-k1o` does not.
  defp leading_letter?(word, letter, value_letters) do
    case Regex.run(~r/^-([A-Za-z][^\s]*)$/, word) do
      [_, cluster] ->
        cluster
        |> String.graphemes()
        |> Enum.reduce_while(false, fn c, _ ->
          cond do
            c == letter -> {:halt, true}
            c in value_letters -> {:halt, false}
            true -> {:cont, false}
          end
        end)

      _ ->
        false
    end
  end

  defp tree_write_cluster?(word),
    do: leading_letter?(word, "o", ~w(L P I H T)) or leading_letter?(word, "R", ~w(L P I H T))

  # uniq [OPTION]... [INPUT [OUTPUT]]; -f/-s/-w take a value.
  defp uniq_operands(["--" | rest]), do: rest
  defp uniq_operands([flag, _value | rest]) when flag in ~w(-f -s -w), do: uniq_operands(rest)
  defp uniq_operands(["-" | rest]), do: ["-" | uniq_operands(rest)]
  defp uniq_operands(["-" <> _ | rest]), do: uniq_operands(rest)
  defp uniq_operands([operand | rest]), do: [operand | uniq_operands(rest)]
  defp uniq_operands([]), do: []

  @curl_write_long ~w(
    --output --remote-name --remote-name-all --remote-header-name --create-dirs
    --output-dir --dump-header --cookie-jar --trace --trace-ascii --libcurl
    --stderr --etag-save --data --data-raw --data-binary --data-urlencode
    --data-ascii --json --form --form-string --upload-file --hsts --alt-svc
  )
  @curl_null_ok ~w(--output --dump-header --cookie-jar --trace --trace-ascii --stderr)
  # Not Z: `-Z` is --parallel and takes no value; reading one hid `-Zo FILE`.
  @curl_value_letters ~w(o T d F X w H b c K E u A e D Y y m U Q P r C t z x)

  defp curl_write_reason([]), do: nil

  defp curl_write_reason(["--expand-" <> _ = flag | _]) do
    write_shaped("curl #{flag} is an option spelling the screen cannot bound")
  end

  defp curl_write_reason(["--" <> _ = flag | rest]) do
    {name, inline} = split_long(flag)
    {value, after_value} = if inline, do: {inline, rest}, else: take_value(rest)

    cond do
      long_flag?(name, ~w(--request)) ->
        curl_method(value) || curl_write_reason(after_value)

      long_flag?(name, ~w(--url)) ->
        curl_scheme(value || "") || curl_write_reason(after_value)

      long_flag?(name, ~w(--proto-default)) ->
        curl_scheme("#{value}://") || curl_write_reason(after_value)

      long_flag?(name, ~w(--write-out)) ->
        curl_format(value) || curl_write_reason(after_value)

      name in @curl_null_ok and value == "/dev/null" ->
        curl_write_reason(after_value)

      long_flag?(name, @curl_write_long) ->
        write_shaped("curl #{name} writes a file or sends a body")

      true ->
        curl_write_reason(rest)
    end
  end

  defp curl_write_reason(["-" <> letters | rest]) when letters != "" do
    curl_cluster(String.graphemes(letters), rest)
  end

  defp curl_write_reason([target | rest]), do: curl_scheme(target) || curl_write_reason(rest)

  # GET/HEAD bounds a request only over http(s): `gopher://` and `dict://`
  # carry raw bytes to the target, and curl GUESSES such a scheme from a
  # scheme-less host (`dict.example.org`).
  @curl_guessed ~r/^(dict|gopher|ftps?|ldaps?|imaps?|smtps?|pop3s?|tftp|telnet|mqtt|rtsp|smbs?)\./i

  defp curl_scheme(target) do
    case Regex.run(~r{^([A-Za-z][A-Za-z0-9+.-]*)://}, target) do
      [_, scheme] ->
        if String.downcase(scheme) not in ["http", "https"],
          do: write_shaped("curl #{scheme}:// is not an http(s) read")

      nil ->
        if Regex.match?(@curl_guessed, target),
          do: write_shaped("curl #{target} has no scheme and curl guesses a non-http one")
    end
  end

  defp curl_cluster([], rest), do: curl_write_reason(rest)
  defp curl_cluster(["O" | _], _rest), do: write_shaped("curl -O writes the response to a file")

  defp curl_cluster([letter | more], rest) do
    if letter in @curl_value_letters do
      {value, rest} = if more == [], do: take_value(rest), else: {Enum.join(more), rest}
      curl_letter(letter, value) || curl_write_reason(rest)
    else
      curl_cluster(more, rest)
    end
  end

  defp curl_letter(letter, value) when letter in ~w(o D c) and value != "/dev/null",
    do: write_shaped("curl -#{letter} writes a file")

  defp curl_letter(letter, _) when letter in ~w(T d F),
    do: write_shaped("curl -#{letter} sends a request body")

  defp curl_letter("X", value), do: curl_method(value)
  defp curl_letter("w", value), do: curl_format(value)
  defp curl_letter(_, _), do: nil

  defp curl_method(method) do
    if String.upcase(method || "") not in ["GET", "HEAD"],
      do: write_shaped("curl -X #{method} is a write method")
  end

  defp curl_format(format) do
    if String.contains?(format || "", "%output{") or String.starts_with?(format || "", "@"),
      do: write_shaped("curl -w %output{…} / @file writes or reads an unseen format")
  end

  # The FIRST word must be a listed verb: a leading flag could eat the next
  # word as its value and smuggle a different verb past the check.
  defp verb_rule(head, [verb | _], verbs) do
    if verb not in verbs do
      not_allowlisted("#{head} #{inspect(verb)} is not a read verb (#{Enum.join(verbs, ", ")})")
    end
  end

  defp verb_rule(head, [], _verbs), do: not_allowlisted("#{head} without a sub-verb")

  # git: `-c`, `--config-env`, `--exec-path`, `--git-dir` and friends rewrite
  # what git runs (an alias `!cmd`, a pager, core.sshCommand, core.fsmonitor),
  # so only `-C <dir>` and the pager-OFF switches may precede the verb.
  @git_read_verbs ~w(
    show log diff status grep ls-files ls-tree rev-parse rev-list cat-file
    blame describe shortlog merge-base name-rev for-each-ref show-ref
    count-objects whatchanged check-ignore
  )
  @git_quiet_globals ~w(--no-pager -P --no-optional-locks)
  @git_exec_long ~w(
    --open-files-in-pager --ext-diff --output --exec --upload-pack --receive-pack
  )

  defp git_rule(["-C", _dir | rest]), do: git_rule(rest)
  defp git_rule([flag | rest]) when flag in @git_quiet_globals, do: git_rule(rest)

  defp git_rule(["-" <> _ = flag | _]) do
    exec_shaped("git #{flag} before the verb can rewrite which program git runs")
  end

  defp git_rule([verb | args]) do
    exec_flag = Enum.find(args, &(long_flag?(&1, @git_exec_long) or short_cluster?(&1, ["O"])))

    cond do
      verb not in @git_read_verbs ->
        not_allowlisted("git sub-verb #{inspect(verb)} is not on the read allowlist")

      Enum.any?(args, &String.contains?(&1, "%G")) ->
        exec_shaped("git %G format placeholders run gpg to verify signatures")

      exec_flag ->
        exec_shaped("git #{verb} #{exec_flag} runs a pager/diff program or writes a file")

      true ->
        nil
    end
  end

  defp git_rule([]), do: not_allowlisted("git without a sub-verb")

  # gh: nouns and their read sub-verbs, mirrored from screen.mjs's
  # GH_READ_NOUNS; `gh api` reads only — a method other than GET/HEAD, or a
  # field (which turns the request into a POST), is a write. Short options are
  # read as getopt clusters (`-XDELETE`, `-fkey=v`) and long ones on any
  # abbreviation (`--meth`).
  @gh_read_nouns %{
    "api" => nil,
    "pr" => ~w(view list checks diff status),
    "issue" => ~w(view list status),
    "run" => ~w(view list watch),
    "repo" => ~w(view list),
    "release" => ~w(view list),
    "workflow" => ~w(view list),
    "cache" => ~w(list),
    "search" => nil,
    "label" => ~w(list),
    "status" => nil
  }
  @gh_value_letters ~w(X H f F p q t R)

  defp gh_rule(["-R", _repo | rest]), do: gh_rule(rest)
  defp gh_rule(["--repo", _repo | rest]), do: gh_rule(rest)

  defp gh_rule([noun | args]) do
    case Map.fetch(@gh_read_nouns, noun) do
      :error -> not_allowlisted("gh #{inspect(noun)} is not on the read allowlist")
      {:ok, nil} -> gh_write_reason(args)
      {:ok, subs} -> verb_rule("gh #{noun}", args, subs) || gh_write_reason(args)
    end
  end

  defp gh_rule([]), do: not_allowlisted("gh without a sub-verb")

  defp gh_write_reason([]), do: nil

  defp gh_write_reason(["--" <> _ = flag | rest]) do
    {name, inline} = split_long(flag)

    cond do
      long_flag?(name, ~w(--field --raw-field --input)) ->
        not_allowlisted("gh #{name} sends a request body (a write)")

      long_flag?(name, ~w(--web)) ->
        not_allowlisted("gh --web launches a browser")

      long_flag?(name, ~w(--method)) ->
        {method, rest} = if inline, do: {inline, rest}, else: take_value(rest)
        gh_method(method) || gh_write_reason(rest)

      true ->
        gh_write_reason(rest)
    end
  end

  defp gh_write_reason(["-" <> letters | rest]) when letters != "" do
    gh_cluster(String.graphemes(letters), rest)
  end

  defp gh_write_reason([_ | rest]), do: gh_write_reason(rest)

  defp gh_cluster([], rest), do: gh_write_reason(rest)

  defp gh_cluster(["w" | _], _rest), do: not_allowlisted("gh -w launches a browser")

  defp gh_cluster([letter | more], rest) when letter in @gh_value_letters do
    {value, rest} = if more == [], do: take_value(rest), else: {Enum.join(more), rest}

    cond do
      letter in ["f", "F"] -> not_allowlisted("gh -#{letter} sends a request body (a write)")
      letter == "X" -> gh_method(value) || gh_write_reason(rest)
      true -> gh_write_reason(rest)
    end
  end

  defp gh_cluster([_ | more], rest), do: gh_cluster(more, rest)

  defp gh_method(method) do
    if String.upcase(method || "") not in ["GET", "HEAD"] do
      not_allowlisted("gh api -X #{method} is a write method")
    end
  end

  defp split_long(flag) do
    case String.split(flag, "=", parts: 2) do
      [name, value] -> {name, value}
      [name] -> {name, nil}
    end
  end

  defp take_value([value | rest]), do: {value, rest}
  defp take_value([]), do: {nil, []}

  # bp: manifest nouns are HTTP calls; the BUILT-INS are what run local code
  # (cmux dispatch --command, chat host add → ssh, cloud/deploy scripts,
  # scaffy apply → sh -c). Those are refused; scaffy keeps its pure verbs.
  @bp_exec_nouns ~w(
    cmux chat chat-host agent dev launch go-live deploy cloud setup uninstall
    upgrade mcp listen attach register server tinker make migrate seed import
    export onramp provider instance vercel completion login signup logout
    subscribe use barkparks doctor style
  )
  @bp_scaffy_verbs ~w(validate fmt discover)

  # …and the WRITES, mirrored from screen.mjs: BP_WRITE_VERBS scanned over
  # every token, and BP_WRITE_COMMANDS (the `<noun> <verb>` pairs bp's own
  # capabilities manifest declares writing).
  @bp_write_verbs ~w(
    create publish patch delete close claim stamp pulse set update rm add import
    apply deploy login logout init run next reopen export restore sync install
    uninstall
  )
  @bp_write_commands ~w(
    access:claim access:grant access:revoke auth:login auth:logout
    auth:mfa-disable auth:mfa-enroll auth:mfa-verify auth:register
    auth:request-reset auth:reset auth:verify-email bulldocs:intent-processed
    bulldocs:patch bulldocs:propose bulldocs:publish chat:approve chat:archive
    chat:create-session chat:interrupt chat:send-message chat:unarchive
    chat:update-session cycle:assign cycle:open cycle:promote cycle:quarantine
    cycle:release-gate-activate cycle:release-gate-open cycle:release-paper-stage
    cycle:result cycle:rollback cycle:seal doc:create doc:create-if-not-exists
    doc:create-or-replace doc:delete doc:discard-draft doc:mutate doc:patch
    doc:publish doc:restore-revision doc:unpublish fleet:beat github:adopt
    media:add-member media:checkout media:delete media:remove-member
    media:revoke-share media:share-collection media:undo-checkout media:update
    media:upload plugin:settings schema:apply schema:delete secret:rm
    secret:scoped-rm secret:scoped-set secret:set session:link-task session:log
    session:open session:publish session:touch share:add share:rm task:claim
    task:close task:move task:next task:pulse task:release task:stage task:stamp
    ticket:answer ticket:close ticket-key:mint ticket-key:pause ticket-key:revoke
    ticket-key:rotate ticket-key:unpause token:create token:revoke webhook:create
    webhook:delete webhook:reenable webhook:replay webhook:rotate
    webhook:test-send webhook:update workspace:create workspace:member-add
    workspace:member-rm workspace:member-role workspace:project-create
  )

  defp bp_rule(args) do
    bp_noun_rule(args) || bp_write_rule(args)
  end

  defp bp_write_rule(args) do
    write =
      Enum.find(args, fn word ->
        String.trim_leading(word, "-") in @bp_write_verbs or
          Regex.match?(~r/^--(file|out|output)(=|$)/, word)
      end)

    if write, do: not_allowlisted("bp #{write} mutates the ledger or writes a file")
  end

  defp bp_noun_rule(args) do
    words = skip_bp_globals(args)
    pair = words |> Enum.take(2) |> Enum.join(":")

    case words do
      [noun | _] when noun in @bp_exec_nouns ->
        exec_shaped("bp #{noun} is a built-in that can run local programs")

      _ when pair in @bp_write_commands ->
        not_allowlisted("bp #{pair} is declared writing by bp's own manifest")

      ["scaffy", verb | _] when verb in @bp_scaffy_verbs ->
        nil

      ["scaffy" | _] ->
        exec_shaped("bp scaffy may only validate, fmt or discover")

      _ ->
        nil
    end
  end

  @go_verbs ~w(test vet list version env doc)
  @go_exec_flags ~w(
    c o exec toolexec vettool testlog coverprofile cpuprofile memprofile
    blockprofile mutexprofile trace outputdir gocoverdir fuzzcachedir
  )

  defp go_rule([verb | args] = all) when verb in @go_verbs do
    exec_flag = Enum.find(args, &(go_flag_name(&1) in @go_exec_flags))

    cond do
      why = go_extra_reason(verb, args) ->
        not_allowlisted(why)

      exec_flag ->
        exec_shaped("go #{exec_flag} runs an arbitrary binary or writes a file")

      true ->
        verb_rule("go", all, @go_verbs)
    end
  end

  defp go_rule(args), do: verb_rule("go", args, @go_verbs)

  # Flags read with their value, in either spelling (`-mod mod`, `--mod=mod`).
  defp go_extra_reason(verb, args) do
    args
    |> Enum.with_index()
    |> Enum.find_value(fn {word, i} ->
      name = go_flag_name(word)
      value = go_flag_value(word, Enum.at(args, i + 1))
      go_flag_reason(verb, name, value)
    end)
  end

  defp go_flag_value(word, next) do
    case String.split(word, "=", parts: 2) do
      [_, value] -> value
      [_] -> next || ""
    end
  end

  defp go_flag_reason("env", name, _) when name in ["w", "u"],
    do: "go env -w/-u rewrites the persistent go environment"

  defp go_flag_reason(_, "mod", value) when value not in ["readonly", "vendor"],
    do: "go -mod=mod rewrites go.mod"

  defp go_flag_reason(_, "modfile", _), do: "go -modfile points the build at another go.mod"
  defp go_flag_reason("doc", "http", _), do: "go doc -http serves docs and opens a browser"

  defp go_flag_reason(_, name, value) when name in ["ldflags", "gcflags", "asmflags"] do
    if value =~ ~r/extld|linkmode|toolexec/, do: "go -#{name} swaps the external linker"
  end

  defp go_flag_reason(_, _, _), do: nil

  # `-test.cpuprofile=` is `-cpuprofile=` to the test binary.
  defp go_flag_name("-" <> _ = word) do
    word
    |> String.trim_leading("-")
    |> String.split("=", parts: 2)
    |> hd()
    |> String.replace_prefix("test.", "")
  end

  defp go_flag_name(_), do: nil

  defp mix_rule(["test" | args]) do
    if flag = any_long_flag?(args, ~w(--cover --export-coverage)) do
      not_allowlisted("mix test #{flag} writes coverage output")
    end
  end

  defp mix_rule(args), do: verb_rule("mix", args, ~w(test))

  @npm_verbs ~w(ls view info outdated why root bin config version)

  defp npm_rule(["config", sub | _]) when sub not in ~w(get list ls) do
    not_allowlisted("npm config #{sub} rewrites .npmrc")
  end

  defp npm_rule(["version", _ | _]) do
    not_allowlisted("npm version with an argument bumps, commits and tags")
  end

  defp npm_rule(args), do: verb_rule("npm", args, @npm_verbs)

  # sed: what makes it safe is the SCRIPT. Ported from screen.mjs's
  # screenSedScript: only `p P = q Q d D n N` and a w-less, e-less `s///`;
  # every flag outside the read-only list (`-i` edits in place, `-f` runs a
  # script file the screen never reads) is refused.
  @sed_flags ~w(
    -n -E -r -s -u -z --quiet --silent --regexp-extended --separate
    --unbuffered --null-data --posix --sandbox
  )

  defp sed_rule([], [], _), do: not_allowlisted("sed without a script")
  defp sed_rule([], scripts, _), do: Enum.find_value(scripts, &sed_script_reason/1)
  defp sed_rule(["--", script | _], [], false), do: sed_rule([], [script], true)
  defp sed_rule(["--" | _], scripts, expr?), do: sed_rule([], scripts, expr?)

  defp sed_rule([flag, script | rest], scripts, _) when flag in ["-e", "--expression"] do
    sed_rule(rest, [script | scripts], true)
  end

  defp sed_rule(["--expression=" <> script | rest], scripts, _) do
    sed_rule(rest, [script | scripts], true)
  end

  defp sed_rule(["-" <> _ = flag | rest], scripts, expr?) do
    if flag in @sed_flags do
      sed_rule(rest, scripts, expr?)
    else
      exec_shaped("sed flag #{inspect(flag)} is not on the read-only allowlist")
    end
  end

  defp sed_rule([script | rest], [], false), do: sed_rule(rest, [script], true)
  defp sed_rule([_file | rest], scripts, expr?), do: sed_rule(rest, scripts, expr?)

  defp sed_script_reason(script) do
    case sed_scan(script) do
      :ok -> nil
      {:error, why} -> exec_shaped("sed #{why}")
    end
  end

  defp sed_scan(<<>>), do: :ok
  defp sed_scan(<<c, rest::binary>>) when c in [?\s, ?\t, ?;], do: sed_scan(rest)

  defp sed_scan(script) do
    case sed_addresses(script) do
      {:ok, rest} -> rest |> String.replace(~r/^[\s!]*/, "") |> sed_command()
      error -> error
    end
  end

  defp sed_addresses(script) do
    case sed_address(script) do
      {:ok, "," <> more} -> sed_address(more)
      other -> other
    end
  end

  defp sed_address(<<c, _::binary>> = s) when c in ?0..?9, do: {:ok, trim_digits(s)}
  defp sed_address("$" <> rest), do: {:ok, rest}
  defp sed_address("/" <> rest), do: sed_regex(rest, ?/)
  defp sed_address(<<?\\, d, rest::binary>>), do: sed_regex(rest, d)
  defp sed_address(s), do: {:ok, s}

  defp trim_digits(s), do: String.replace(s, ~r/^\d+/, "")

  # Advance past a `d`-delimited span honouring backslash escapes.
  defp sed_delimited(<<?\\, _, rest::binary>>, d), do: sed_delimited(rest, d)
  defp sed_delimited(<<d, rest::binary>>, d), do: {:ok, rest}
  defp sed_delimited(<<_, rest::binary>>, d), do: sed_delimited(rest, d)
  defp sed_delimited(<<>>, _d), do: {:error, "address or s/// is unterminated"}

  # A REGEX part (address, s/// pattern). A bracket expression is skipped
  # whole, and one that holds the delimiter is refused: POSIX/BSD sed read
  # `[/]` as a literal `/`, other seds end the regex there — so `s/[/]/g;s|a|/w
  # f|` is two harmless commands to one sed and a FILE WRITE to the other.
  defp sed_regex(<<?\\, _, rest::binary>>, d), do: sed_regex(rest, d)
  defp sed_regex(<<d, rest::binary>>, d), do: {:ok, rest}
  defp sed_regex(<<?[, rest::binary>>, d), do: rest |> bracket_start() |> sed_bracket(d)
  defp sed_regex(<<_, rest::binary>>, d), do: sed_regex(rest, d)
  defp sed_regex(<<>>, _d), do: {:error, "address or s/// is unterminated"}

  defp bracket_start("^" <> rest), do: bracket_first(rest)
  defp bracket_start(rest), do: bracket_first(rest)
  defp bracket_first("]" <> rest), do: rest
  defp bracket_first(rest), do: rest

  defp sed_bracket(<<?[, c, rest::binary>>, d) when c in ~c":.=", do: sed_class(rest, c, d)
  defp sed_bracket(<<?], rest::binary>>, d), do: sed_regex(rest, d)
  defp sed_bracket(<<d, _::binary>>, d), do: {:error, "a bracket expression holds the delimiter"}
  defp sed_bracket(<<_, rest::binary>>, d), do: sed_bracket(rest, d)
  defp sed_bracket(<<>>, _d), do: {:error, "bracket expression is unterminated"}

  defp sed_class(<<c, ?], rest::binary>>, c, d), do: sed_bracket(rest, d)
  defp sed_class(<<_, rest::binary>>, c, d), do: sed_class(rest, c, d)
  defp sed_class(<<>>, _c, _d), do: {:error, "character class is unterminated"}

  defp sed_command(<<>>), do: :ok

  defp sed_command(<<c, rest::binary>>) when c in ~c"pP=qQdDnN" do
    rest |> String.replace(~r/^[\s\d]*/, "") |> sed_scan()
  end

  defp sed_command(<<?s, d, rest::binary>>) when d not in ~c" \t\\\n" do
    with {:ok, rest} <- sed_regex(rest, d),
         {:ok, rest} <- sed_delimited(rest, d) do
      [flags] = Regex.run(~r/^[A-Za-z0-9]*/, rest)
      after_flags = binary_part(rest, byte_size(flags), byte_size(rest) - byte_size(flags))
      sed_subst_flags(flags, after_flags)
    end
  end

  defp sed_command(<<c, _::binary>>) do
    {:error, "script command #{inspect(<<c>>)} is not a read-only print form"}
  end

  defp sed_subst_flags(flags, rest) do
    cond do
      String.contains?(flags, "e") -> {:error, "s///e EXECUTES its result as a command"}
      String.contains?(flags, "w") -> {:error, "s///w WRITES to a file"}
      Regex.match?(~r/^[gpim0-9]*$/, flags) -> sed_scan(rest)
      true -> {:error, "s/// flag #{inspect(flags)} is not read-only"}
    end
  end

  # ssh: the LOCAL side must not run anything (ProxyCommand, LocalCommand,
  # KnownHostsCommand, a config file, a PKCS#11 provider), and the REMOTE side
  # is a command string the remote shell parses again — so it is rebuilt from
  # argv exactly as ssh does (words joined by spaces) and screened as a
  # command of its own, one hop deep.
  # Forwarding letters (-L -R -D -W -S) are absent on purpose: each can name a
  # socket path the command creates, and a read needs none of them.
  @ssh_value_letters ~c"Bbceilmp"
  # Not X/Y (the client runs xauth locally and writes a file), A (agent
  # forwarding), t (a remote pager), f/M/g (background, master, gateway).
  @ssh_bool_letters ~c"46CKknqTvx"
  @ssh_inert_options ~w(
    batchmode connecttimeout stricthostkeychecking serveraliveinterval
    serveralivecountmax loglevel identitiesonly identityfile port user
    connectionattempts compression hostkeyalias addressfamily
  )

  defp ssh_rule(_args, :remote), do: exec_shaped("an ssh inside an ssh is a hop not followed")
  defp ssh_rule(args, :local), do: ssh_flags(args)

  defp ssh_flags(["--", dest | remote]), do: ssh_remote(dest, remote)
  defp ssh_flags(["-o", opt | rest]), do: ssh_option(opt, rest)
  defp ssh_flags(["-o" <> opt | rest]) when opt != "", do: ssh_option(opt, rest)

  defp ssh_flags(["-" <> flags | rest]) when flags != "" do
    ssh_cluster(String.to_charlist(flags), rest)
  end

  defp ssh_flags([dest | remote]), do: ssh_remote(dest, remote)
  defp ssh_flags([]), do: not_allowlisted("ssh without a destination")

  defp ssh_cluster([], rest), do: ssh_flags(rest)
  defp ssh_cluster([c | more], rest) when c in @ssh_bool_letters, do: ssh_cluster(more, rest)
  defp ssh_cluster([c], [_value | rest]) when c in @ssh_value_letters, do: ssh_flags(rest)
  defp ssh_cluster([c | _value], rest) when c in @ssh_value_letters, do: ssh_flags(rest)
  defp ssh_cluster([?o], [opt | rest]), do: ssh_option(opt, rest)
  defp ssh_cluster([?o | opt], rest), do: ssh_option(to_string(opt), rest)

  defp ssh_cluster([c | _], _rest) do
    exec_shaped("ssh -#{<<c>>} can run a local program or skip the remote command")
  end

  defp ssh_option(opt, rest) do
    name = opt |> String.split(~r/[=\s]/, parts: 2) |> hd() |> String.downcase()

    if name in @ssh_inert_options do
      ssh_flags(rest)
    else
      exec_shaped("ssh -o #{opt} is not an inert option (ProxyCommand and kin run commands)")
    end
  end

  defp ssh_remote(_dest, []) do
    not_allowlisted("ssh without a remote command opens an interactive shell")
  end

  defp ssh_remote(_dest, remote) do
    case screen_command(Enum.join(remote, " "), :remote) do
      :ok -> nil
      {:error, why} -> {:error, "#{why} (in the command ssh hands the remote shell)"}
    end
  end

  # ─── level internals ────────────────────────────────────────────────────

  defp walk_levels(command, mask) do
    {best, saw_artifact_read?} =
      command
      |> split_segments(mask)
      |> Enum.reduce({nil, false}, fn {raw, seg_mask}, {best, artifact?} ->
        case segment_level(raw, seg_mask) do
          nil -> {best, artifact?}
          "L4" -> {best, true}
          level -> {stronger(best, level), artifact?}
        end
      end)

    # L4 is a statement about the read's TARGET, not a rung competing with
    # L1-L3, and it sits BELOW L3 on the ladder. So a pipeline that reads an
    # artifact and hands it to a local consumer — `cat docs/openapi.json | jq .`
    # — is an artifact read, not a source read; but an artifact read beside a
    # remote one never caps that remote read.
    cond do
      saw_artifact_read? and best in [nil, "L3"] -> "L4"
      is_nil(best) -> "L6"
      true -> best
    end
  end

  defp strongest_rung(a, b), do: if(rank(a) <= rank(b), do: a, else: b)

  defp stronger(nil, level), do: level
  defp stronger(best, level), do: if(rank(level) < rank(best), do: level, else: best)

  # The level of ONE segment, or nil when the segment classifies nothing (a
  # `cd`, a loop keyword, an unknown head).
  defp segment_level(raw, mask_text) do
    command = trim_segment(raw)

    if command == "" do
      nil
    else
      masked = trim_segment(mask_text)
      {head, raw_head, rest} = head_token(command)

      # Mention-immunity: a READER head can never itself BE an ssh/gh/git-show
      # invocation, so a blessed token under one is always a MENTION —
      # including the unquoted `grep -rn ssh root@host docs/`, which quote
      # masking alone cannot see. But a process/command substitution under a
      # reader head is a REAL invocation: `diff <(git show origin/main:x) x`
      # genuinely reads origin, and demoting it would break the standing
      # zero-false-demotion bar.
      mention_only? = head in @reader_heads and not Regex.match?(~r/[<>$]\(/, masked)

      # A segment HEADED BY the command itself is never a mention of it: its
      # own quoted arguments belong to it. `ssh "root@host" uptime` read
      # through the mask demoted a live production read L1→L6.
      probe = fn name -> if head == name, do: command, else: masked end

      classify(head, raw_head, rest, command, mention_only?, probe)
    end
  end

  defp classify(head, raw_head, rest, command, mention_only?, probe) do
    cond do
      # L1 — a running system was touched.
      head == "ssh" ->
        "L1"

      registry_read?(head, rest) ->
        "L1"

      # `gh api https://host/…` sends a full URL as-is: a curl to that host.
      head == "gh" and Enum.any?(rest, &String.contains?(&1, "://")) ->
        "L1"

      head in ["curl", "wget"] ->
        # The URL is read from the ORIGINAL segment, quotes and all. The head
        # gate is what keeps a MENTIONED url — `grep -n 'https://…' src.ts` —
        # from ever reaching this branch.
        if fetch_reaches_remote?(head, command), do: "L1", else: "L3"

      head == "" ->
        nil

      # L2 — origin/main, or another remote read through a remote-API client.
      not mention_only? and
          (Regex.match?(@git_show_remote, probe.("git")) or
             Regex.match?(@gh_api, probe.("gh"))) ->
        "L2"

      head in @remote_api_heads ->
        cond do
          loopback_server?(head, command) -> "L3"
          head == "bp" and local_scaffy_invocation?(command) -> "L3"
          true -> "L2"
        end

      # L4 — the read's TARGET is a known generated artifact. Checked BEFORE
      # the generic L3 family: `cat docs/openapi.json` is an artifact read,
      # not a source read.
      head in @reader_heads and Enum.any?(rest, &generated_artifact_path?(unquote_token(&1))) ->
        "L4"

      # L3 — local checkout: reads, scoped grep, local tests, node <script>.
      head in @l3_heads ->
        "L3"

      Regex.match?(~r/^\.{0,2}\//, raw_head) ->
        "L3"

      # A wrapper reads nothing.
      true ->
        nil
    end
  end

  # A package-registry or module-proxy query reads a RUNNING remote service.
  defp registry_read?("npm", [verb | _]) when verb in ~w(view info show v outdated), do: true
  defp registry_read?("pnpm", [verb | _]) when verb in ~w(view info outdated), do: true

  defp registry_read?("go", ["list" | args]) do
    names = Enum.map(args, &go_flag_name/1)

    # Any `go list -m` may fetch module files from the proxy.
    "m" in names
  end

  defp registry_read?(_, _), do: false

  defp generated_artifact_path?(token) do
    Enum.any?(@generated_artifact_patterns, &Regex.match?(&1, token))
  end

  defp unquote_token(token), do: String.replace(token, ~r/^['"]|['"]$/, "")

  # ─── the `bp scaffy` carve-out ──────────────────────────────────────────

  # Five `bp scaffy` verbs are PURE LOCAL and touch no server — scaffy_cmd.go's
  # own header states it. So a URL-free `bp scaffy validate|fmt|run|remove|
  # discover …` re-derives its fact from the LOCAL CHECKOUT (L3), and filing it
  # at the remote-API L2 is a one-level authority INFLATION.
  #
  # THE ANCHOR (why not a bare "is `scaffy` in the tokens"): a bare membership
  # test matches the word ANYWHERE, so a genuine REMOTE read that merely
  # carries it as an ARGUMENT — `bp task get scaffy validate x.scaffy` — was
  # mis-read as a local verb and OVER-DEMOTED L2→L3, making the ceiling refuse
  # an honest L2 claim. The verb counts only when `scaffy` sits at the
  # SUBCOMMAND position.
  defp local_scaffy_invocation?(command) do
    if url_hosts(command) != [] do
      false
    else
      case head_token(command) do
        {"bp", _raw, rest} -> scaffy_verb_is_local?(skip_bp_globals(rest))
        _ -> false
      end
    end
  end

  defp scaffy_verb_is_local?(["scaffy" | tail]) do
    tail
    |> Enum.reject(&String.starts_with?(&1, "-"))
    |> case do
      [verb | _] -> verb in @local_scaffy_verbs
      [] -> false
    end
  end

  defp scaffy_verb_is_local?(_), do: false

  # Walk to the subcommand: skip leading global flags, consuming the value each
  # value-taking global takes vs a boolean/unknown flag. A long `--flag=value`
  # is self-contained; a short `-o=json` is not the globals.go inline form but
  # its value is attached either way, so it lands correctly.
  defp skip_bp_globals([tok | tail] = tokens) do
    if String.starts_with?(tok, "-") do
      inline_long? = String.starts_with?(tok, "--") and String.contains?(tok, "=")

      cond do
        inline_long? -> skip_bp_globals(tail)
        tok in @scaffy_anchor_value_globals -> skip_bp_globals(Enum.drop(tail, 1))
        true -> skip_bp_globals(tail)
      end
    else
      tokens
    end
  end

  defp skip_bp_globals([]), do: []

  # ─── URLs ───────────────────────────────────────────────────────────────

  defp url_hosts(command) do
    @url_token
    |> Regex.scan(command)
    |> Enum.map(fn [_full, host] -> normalize_host(host) end)
  end

  defp normalize_host(host) do
    if String.starts_with?(host, "[") and String.ends_with?(host, "]") and byte_size(host) >= 2 do
      binary_part(host, 1, byte_size(host) - 2)
    else
      host
    end
  end

  # A curl/wget reaches a running system unless EVERY target it names is
  # loopback. Read from the shell words (so `http''://host` is `http://host`),
  # with or without a scheme (`curl example.com` is a remote read), past any
  # userinfo (`http://localhost:x@example.com/` goes to example.com), and a
  # flag that re-routes the request (`--connect-to`, `--resolve`, a proxy) is
  # remote by construction.
  @fetch_route_long ~w(
    --connect-to --resolve --proxy --preproxy --socks4 --socks4a --socks5
    --socks5-hostname --proxy1.0 --doh-url --execute --config --input-file
  )
  @fetch_value_long ~w(
    --header --data --data-raw --data-binary --data-urlencode --data-ascii --json
    --output --write-out --request --user-agent --user --cookie --cookie-jar
    --max-time --connect-timeout --range --referer --upload-file --form --config
    --dump-header --cert --key --cacert --capath --retry --retry-delay
    --retry-max-time --limit-rate --max-filesize --interface --local-port
    --stderr --trace --trace-ascii --continue-at --ciphers --output-document
    --output-file --append-output --tries --timeout --wait --directory-prefix
  )
  @fetch_value_letters %{
    "curl" => ~w(H d o w X A u b c m r e T F K D E Y y z C t U Q P),
    "wget" => ~w(O o a t T w U P i B)
  }
  @fetch_route_letters %{"curl" => ~w(x K), "wget" => ~w(e i)}

  defp fetch_reaches_remote?(head, command) do
    command
    |> blank_redirections()
    |> shell_words()
    |> Enum.drop_while(&(&1 != head and not String.ends_with?(&1, "/" <> head)))
    |> Enum.drop(1)
    |> fetch_targets(head, [])
    |> case do
      :remote -> true
      [] -> true
      hosts -> Enum.any?(hosts, &(not Regex.match?(@loopback_host, &1)))
    end
  end

  # Redirections are found on the MASK, so a quoted `'>'` (a value such as a
  # proxy user) stays a word and cannot swallow the URL after it. A fetch
  # that names no target at all is rated remote: it fails closed.
  defp blank_redirections(command) do
    %{mask: mask} = lex(command)

    ~r/(?<![^\s])\d*(?:>>?|<)(?:&\S*|\s*[^\s|&;]+)/
    |> Regex.scan(mask, return: :index)
    |> Enum.reduce(command, fn [{at, len}], acc ->
      binary_part(acc, 0, at) <> String.duplicate(" ", len) <>
        binary_part(acc, at + len, byte_size(acc) - at - len)
    end)
  end

  defp fetch_targets([], _head, hosts), do: hosts
  defp fetch_targets(["--" | rest], _head, hosts), do: hosts ++ Enum.map(rest, &target_host/1)

  defp fetch_targets(["--" <> _ = flag | rest], head, hosts) do
    {name, inline} = split_long(flag)

    cond do
      String.starts_with?(name, "--expand-") or
          Enum.any?(@fetch_route_long, &String.starts_with?(&1, name)) ->
        :remote

      name == "--url" ->
        {url, rest} = if inline, do: {inline, rest}, else: take_value(rest)
        fetch_targets(rest, head, [target_host(url || "") | hosts])

      name in @fetch_value_long and inline == nil ->
        fetch_targets(Enum.drop(rest, 1), head, hosts)

      true ->
        fetch_targets(rest, head, hosts)
    end
  end

  defp fetch_targets(["-" <> letters | rest], head, hosts) when letters != "" do
    fetch_cluster(String.graphemes(letters), rest, head, hosts)
  end

  defp fetch_targets([word | rest], head, hosts),
    do: fetch_targets(rest, head, [target_host(word) | hosts])

  defp fetch_cluster([], rest, head, hosts), do: fetch_targets(rest, head, hosts)

  defp fetch_cluster([letter | more], rest, head, hosts) do
    cond do
      letter in Map.fetch!(@fetch_route_letters, head) ->
        :remote

      letter not in Map.fetch!(@fetch_value_letters, head) ->
        fetch_cluster(more, rest, head, hosts)

      more == [] ->
        fetch_targets(Enum.drop(rest, 1), head, hosts)

      true ->
        fetch_targets(rest, head, hosts)
    end
  end

  # `scheme://user:pw@host:port/path` → `host`; a bracketed IPv6 keeps its
  # inside. No scheme is read the way curl reads it: as a host.
  defp target_host(word) do
    authority =
      word
      |> String.replace(~r{^[A-Za-z][A-Za-z0-9+.-]*://}, "")
      |> String.split(~r{[/?#]}, parts: 2)
      |> hd()
      |> String.split("@")
      |> List.last()

    case Regex.run(~r/^\[([^\]]*)\]/, authority) do
      [_, inside] -> String.downcase(inside)
      nil -> authority |> String.split(":", parts: 2) |> hd() |> String.downcase()
    end
  end

  # bp and gh talk to their configured server. Only a server FLAG naming a
  # loopback host makes the call local — a loopback URL elsewhere in the
  # arguments (`gh issue list --search http://localhost`) is a search term.
  @server_flags %{"bp" => ~w(-s --server), "gh" => ~w(--hostname)}

  defp loopback_server?(head, command) do
    flags = Map.fetch!(@server_flags, head)

    command
    |> shell_words()
    |> server_values(flags)
    |> case do
      [] -> false
      hosts -> Enum.all?(hosts, &Regex.match?(@loopback_host, target_host(&1)))
    end
  end

  defp server_values(words, flags) do
    words
    |> Enum.chunk_every(2, 1, [nil])
    |> Enum.flat_map(fn [word, next] -> server_value(word, next, flags) end)
  end

  defp server_value("-s" <> attached, _next, flags) when attached != "" and "-s" in flags,
    do: [attached]

  defp server_value(word, next, flags) do
    case String.split(word, "=", parts: 2) do
      [flag, value] -> if flag in flags, do: [value], else: []
      [flag] -> if flag in flags and next != nil, do: [next], else: []
    end
  end

  # ─── the parseability floor ─────────────────────────────────────────────

  # An unquoted parenthetical whose first word is not a plausible command head
  # is an aside: `(count)`, `(restore honest footer)`. A real subshell —
  # `(cd __preview__ && node smoke.mjs)` — opens on a known head and is left
  # alone. A function-call paren (`count(…)`) is attached to a word character
  # and never examined.
  defp parenthetical_is_prose?(mask) do
    @paren_group
    |> Regex.scan(mask)
    |> Enum.any?(fn [_full, _lead, inner] ->
      case String.trim(inner) do
        "" ->
          false

        text ->
          {head, _raw, _rest} = head_token(text)
          head not in @known_heads
      end
    end)
  end

  defp segment_reads_as_prose?({_raw, seg_mask}) do
    {_head, raw_head, _rest} = head_token(trim_segment(seg_mask))

    (raw_head != "" and Regex.match?(@slash_joined_head, raw_head)) or
      segment_is_prose?(seg_mask)
  end

  # A SEGMENT is prose when it has several words, an unrecognisable head that
  # is not path-shaped, and none of the marks an invocation leaves behind — a
  # flag, a path argument, an assignment, a redirection.
  defp segment_is_prose?(seg_mask) do
    trimmed = trim_segment(seg_mask)
    tokens = String.split(trimmed, ~r/\s+/, trim: true)

    if length(tokens) < 3 do
      false
    else
      {head, raw_head, _rest} = head_token(trimmed)

      cond do
        head == "" -> false
        # `probe: add migration_lock: false to …` — a head ending in a colon is
        # a NOTE LABEL. No program is invoked by that name, and the suppressors
        # below (it carries a slash!) would otherwise wave it through.
        String.ends_with?(head, ":") -> true
        head in @known_heads -> false
        Regex.match?(~r{[./]}, raw_head) -> false
        Enum.any?(tokens, &Regex.match?(~r/^-{1,2}[A-Za-z]/, &1)) -> false
        Enum.any?(tokens, &String.contains?(&1, "/")) -> false
        Enum.any?(tokens, &prose_disqualifying_char?/1) -> false
        true -> true
      end
    end
  end

  defp prose_disqualifying_char?(token) do
    String.contains?(token, "=") or String.contains?(token, ">") or String.contains?(token, "<")
  end

  # ─── tokenising ─────────────────────────────────────────────────────────

  # THE LEXER. Returns a SAME-LENGTH mask plus the byte spans of every
  # substitution body, and whether every quote and substitution closed.
  #
  # In the mask, single-quoted content becomes `x` (inert in every POSIX
  # shell). Double-quoted content becomes `x` EXCEPT what sh still expands
  # there — a `$` that starts an expansion and a backtick — which stays raw,
  # because masking those was how `grep -n "$(id)" .` read as a plain grep.
  # A backslash and the byte it escapes become `xx` in both contexts, so an
  # escaped quote (`\'`) can never open a span sh does not open. `$'…'`
  # escapes its own quote too (`$'\''` is ONE quoted `'`), and a lexer that
  # missed that saw a quoted span where sh saw `; cmd ;` in the clear.
  #
  # BYTE offsets are preserved so a caller can slice the ORIGINAL string by
  # positions found in the mask. Byte-level (not grapheme-level) on purpose: a
  # multi-byte grapheme replaced by a one-byte `x` would shift every later
  # offset. Quote characters are ASCII, and a UTF-8 continuation byte can
  # never collide with one.
  defp lex(command) do
    {acc, bodies, state, frames} = scan(:binary.bin_to_list(command), 0, {[], [], :plain, []})
    status = if state == :plain and frames == [], do: :ok, else: :unterminated
    mask = acc |> Enum.reverse() |> :erlang.list_to_binary()
    %{mask: mask, bodies: Enum.reverse(bodies), status: status}
  end

  defp scan([], _pos, result), do: result

  defp scan(bytes, pos, {acc, bodies, state, frames}) do
    {taken, out, state, frames, bodies} = step(bytes, pos, state, frames, bodies)
    scan(Enum.drop(bytes, taken), pos + taken, {Enum.reverse(out, acc), bodies, state, frames})
  end

  # Bytes after a `$` that start an expansion sh performs inside "…".
  @expansion_start Enum.concat([~c"{_@*#?$!-", ?a..?z, ?A..?Z, ?0..?9])

  # step(bytes, pos, state, frames, bodies) ->
  #   {bytes consumed, mask bytes emitted, state, frames, bodies}
  # frames: {:paren, depth, return_state, body_start} | {:tick, return_state, body_start}

  # single quotes: nothing escapes, nothing expands
  defp step([?' | _], _, :single, f, b), do: {1, [?'], :plain, f, b}
  defp step([?\n | _], _, s, f, b) when s != :plain, do: {1, [?\n], s, f, b}
  defp step(_, _, :single, f, b), do: {1, [?x], :single, f, b}

  # $'…': a backslash escapes the next byte, the quote included
  defp step([?\\, _ | _], _, :ansi, f, b), do: {2, [?x, ?x], :ansi, f, b}
  defp step([?' | _], _, :ansi, f, b), do: {1, [?'], :plain, f, b}
  defp step(_, _, :ansi, f, b), do: {1, [?x], :ansi, f, b}

  # double quotes: `$` expansions and backticks stay live
  defp step([?\\, _ | _], _, :double, f, b), do: {2, [?\\, ?x], :double, f, b}
  defp step([?" | _], _, :double, f, b), do: {1, [?"], :plain, f, b}

  defp step([?$, ?( | _], pos, :double, f, b),
    do: {2, [?$, ?(], :plain, paren(f, :double, pos), b}

  defp step([?$, c | _], _, :double, f, b) when c in @expansion_start,
    do: {2, [?$, c], :double, f, b}

  defp step([?$ | _], _, :double, f, b), do: {1, [?$], :double, f, b}
  defp step([?! | _], _, :double, f, b), do: {1, [?!], :double, f, b}

  defp step([?` | _], pos, :double, f, b), do: {1, [?`], :plain, tick(f, :double, pos), b}
  defp step(_, _, :double, f, b), do: {1, [?x], :double, f, b}

  # unquoted
  defp step([?\\, _ | _], _, :plain, f, b), do: {2, [?\\, ?x], :plain, f, b}
  defp step([?' | _], _, :plain, f, b), do: {1, [?'], :single, f, b}
  defp step([?" | _], _, :plain, f, b), do: {1, [?"], :double, f, b}
  defp step([?$, ?' | _], _, :plain, f, b), do: {2, [?$, ?'], :ansi, f, b}
  defp step([?$, ?" | _], _, :plain, f, b), do: {2, [?$, ?"], :double, f, b}

  defp step([c, ?( | _], pos, :plain, f, b) when c in ~c"$<>",
    do: {2, [c, ?(], :plain, paren(f, :plain, pos), b}

  defp step([?( | _], _, :plain, [{:paren, d, r, s} | f], b),
    do: {1, [?(], :plain, [{:paren, d + 1, r, s} | f], b}

  defp step([?) | _], p, :plain, [{:paren, 1, r, s} | f], b), do: {1, [?)], r, f, body(b, s, p)}

  defp step([?) | _], _, :plain, [{:paren, d, r, s} | f], b),
    do: {1, [?)], :plain, [{:paren, d - 1, r, s} | f], b}

  defp step([?` | _], pos, :plain, [{:tick, r, s} | f], b), do: {1, [?`], r, f, body(b, s, pos)}
  defp step([?` | _], pos, :plain, f, b), do: {1, [?`], :plain, tick(f, :plain, pos), b}
  defp step([c | _], _, :plain, f, b), do: {1, [c], :plain, f, b}

  # A `$(`/`<(`/`>(` opener is two bytes, a backtick one; the body starts after.
  defp paren(frames, return_to, pos), do: [{:paren, 1, return_to, pos + 2} | frames]
  defp tick(frames, return_to, pos), do: [{:tick, return_to, pos + 1} | frames]
  defp body(bodies, start, pos), do: [{start, pos - start} | bodies]

  # argv after quote removal, split on unquoted blanks. The screen has
  # already refused every expansion, so this IS what the program receives.
  defp shell_words(text), do: words(:binary.bin_to_list(text), :plain, [], [], false)

  defp words([], _state, cur, acc, has), do: Enum.reverse(push_word(cur, acc, has))
  defp words([?\\, c | rest], :plain, cur, acc, _), do: words(rest, :plain, [c | cur], acc, true)
  defp words([?' | rest], :plain, cur, acc, _), do: words(rest, :single, cur, acc, true)
  defp words([?" | rest], :plain, cur, acc, _), do: words(rest, :double, cur, acc, true)

  defp words([c | rest], :plain, cur, acc, has) when c in [?\s, ?\t],
    do: words(rest, :plain, [], push_word(cur, acc, has), false)

  defp words([c | rest], :plain, cur, acc, _), do: words(rest, :plain, [c | cur], acc, true)
  defp words([?' | rest], :single, cur, acc, has), do: words(rest, :plain, cur, acc, has)
  defp words([c | rest], :single, cur, acc, has), do: words(rest, :single, [c | cur], acc, has)

  defp words([?\\, c | rest], :double, cur, acc, has) when c in ~c"$`\"\\\n",
    do: words(rest, :double, [c | cur], acc, has)

  defp words([?" | rest], :double, cur, acc, has), do: words(rest, :plain, cur, acc, has)
  defp words([c | rest], :double, cur, acc, has), do: words(rest, :double, [c | cur], acc, has)

  defp push_word(_cur, acc, false), do: acc
  defp push_word(cur, acc, true), do: [cur |> Enum.reverse() |> :erlang.list_to_binary() | acc]

  # Split a compound on its UNQUOTED control operators. Positions come from the
  # mask (with descriptor dups blanked, so `2>&1` is not a `&`); the slices
  # come from the original, so a segment keeps its real bytes.
  defp split_segments(command, mask) do
    op_mask = Regex.replace(@fd_dup_any, mask, &String.duplicate("x", byte_size(&1)))

    cuts =
      @segment_operator
      |> Regex.scan(op_mask, return: :index)
      |> Enum.map(fn [{start, len} | _] -> {start, start + len} end)

    {spans, from} =
      Enum.reduce(cuts, {[], 0}, fn {start, stop}, {acc, from} ->
        {[{from, max(start - from, 0)} | acc], stop}
      end)

    [{from, byte_size(command) - from} | spans]
    |> Enum.reverse()
    |> Enum.map(fn {offset, len} ->
      {binary_part(command, offset, len), binary_part(mask, offset, len)}
    end)
    |> Enum.reject(fn {raw, _mask} -> String.trim(raw) == "" end)
  end

  # Trim subshell/group punctuation and redirections that survive the split, so
  # `(cd x` and `tail -1)` still find their head.
  defp trim_segment(text) do
    text
    |> String.replace(~r/^[\s(){}]+/, "")
    |> String.replace(~r/[\s(){}]+$/, "")
    |> String.trim()
  end

  # {head, raw_head, rest} — the first command word past env assignments,
  # segment keywords and harmless prefix wrappers. `head` is the basename (so
  # `/usr/bin/grep` heads as `grep`); `raw_head` keeps the written form,
  # because `./run.sh` levels on its shape, not its name.
  # Words after the shell's quote removal: `"curl" https://x` and `\ssh h`
  # run curl and ssh, so they must level as curl and ssh.
  defp head_token(command) do
    command
    |> String.trim()
    |> shell_words()
    |> walk_head()
  end

  defp walk_head([]), do: {"", "", []}

  defp walk_head([token | rest]) do
    if Regex.match?(~r/^[A-Za-z_][A-Za-z0-9_]*=/, token) do
      walk_head(rest)
    else
      bare = Regex.replace(~r{^.*/}, token, "")

      cond do
        bare in @segment_keywords ->
          walk_head(rest)

        bare in @prefix_wrappers ->
          # `timeout 10 cmd` — skip a numeric duration argument.
          walk_head(drop_duration(rest))

        true ->
          {bare, token, rest}
      end
    end
  end

  defp drop_duration([token | rest]) do
    if Regex.match?(~r/^\d+[smh]?$/, token), do: rest, else: [token | rest]
  end

  defp drop_duration([]), do: []

  defp rank(level) when is_binary(level), do: Map.get(@levels, level)
  defp rank(_), do: nil
end
