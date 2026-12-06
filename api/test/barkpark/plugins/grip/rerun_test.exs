defmodule Barkpark.Plugins.Grip.RerunTest do
  @moduledoc """
  The `rerun` grammar in isolation — the ladder, the ceiling and the
  fail-closed screen. Pure: no DB, no plugin registry, no dispatcher.

  What each block is buying:

    * **the ladder** — one honest command per rung, plus the two shapes the
      Node grammar records as its OWN past failures (a bracketed-IPv6 loopback
      url falsely promoted to L1; an `ssh` with flags before the `@` falsely
      demoted from L1).
    * **evidence is L6 by construction** — the grammar must not read the
      narrative fields. The only way to assert that from outside is to hand it
      a command whose PROSE screams L1 and check the level stays where the
      INVOCATION puts it.
    * **the ceiling** — able to refuse (a claim above), able to pass (equal),
      able to under-claim (below).
    * **the screen** — each of its five refusal codes, and an admission.
    * **one command cannot carry another** — every way a shell string can
      run a second command (separators, a lone `&`, substitutions, here-docs,
      expansions, `$'…'`, comments, escaped quotes and newlines, wrappers and
      interpreters, exec-shaped flags, ssh's remote half) is refused, quoted
      operators stay data, and the level of a compound is the strongest of
      its segments and substitution bodies.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Plugins.Grip.Rerun

  describe "derive_level/1 — the ladder" do
    test "L1: an ssh read of a running host" do
      assert Rerun.derive_level("ssh root@89.167.28.206 'systemctl is-active barkpark'") == "L1"
    end

    test "L1: flags between ssh and the user@host do not demote" do
      # The Node grammar's own recorded failure: an adjacency regex
      # false-demoted a genuine `ssh -o BatchMode=yes … root@…` read.
      assert Rerun.derive_level("ssh -o BatchMode=yes -i ~/.ssh/k root@example.com uptime") ==
               "L1"
    end

    test "L1: a curl to a non-loopback host" do
      assert Rerun.derive_level("curl -s https://api.barkpark.cloud/api/schemas") == "L1"
    end

    test "L3: a loopback curl reads the LOCAL dev system, not a running system" do
      assert Rerun.derive_level("curl -s http://localhost:4000/api/schemas") == "L3"
    end

    test "L3: a BRACKETED IPv6 loopback is normalised, not read as host `[`" do
      # The naive host pattern stops at the first colon and captures a bare
      # `[`, which fails the loopback test and FALSELY PROMOTES this to L1.
      assert Rerun.derive_level("curl -s http://[::1]:4000/api/schemas") == "L3"
    end

    test "L2: git show against a remote ref" do
      assert Rerun.derive_level("git show origin/main:api/mix.exs") == "L2"
    end

    test "L3: git show against the local object store is NOT L2" do
      assert Rerun.derive_level("git show HEAD:api/mix.exs") == "L3"
    end

    test "L2: gh api, and a bare remote-API client" do
      assert Rerun.derive_level("gh api repos/FRIKKern/barkpark/pulls/14383") == "L2"
      assert Rerun.derive_level("bp task get tgw10-bl-server-side-type-fact-hook -o json") == "L2"
    end

    test "L3: a URL-free local `bp scaffy` verb touches only the cwd tree" do
      assert Rerun.derive_level("bp scaffy validate x.scaffy") == "L3"
    end

    test "L2: `scaffy` as an ARGUMENT is not a scaffy verb" do
      # A bare membership test matches the word anywhere and OVER-DEMOTES a
      # genuine remote read L2→L3, making the ceiling refuse an honest claim.
      assert Rerun.derive_level("bp task get scaffy validate x.scaffy") == "L2"
    end

    test "L3: local reads, scoped grep and local test runs" do
      assert Rerun.derive_level("grep -rn 'before_publish' api/lib/barkpark/plugins") == "L3"
      assert Rerun.derive_level("CC=clang mix test test/barkpark/plugins/grip") == "L3"
      assert Rerun.derive_level("node tooling/grip/ledger.mjs fold") == "L3"
    end

    test "L4: a read whose TARGET is a known generated artifact" do
      assert Rerun.derive_level("jq '.paths | length' docs/openapi.json") == "L4"
    end

    test "L4: an artifact read piped to a local consumer stays an artifact read" do
      assert Rerun.derive_level("cat docs/openapi.json | jq .") == "L4"
    end

    test "L6: no command at all" do
      assert Rerun.derive_level("") == "L6"
      assert Rerun.derive_level(nil) == "L6"
    end

    test "L6: a shape the grammar cannot classify demotes, it does not raise" do
      assert Rerun.derive_level("frobnicate --all --please") == "L6"
    end

    test "the STRONGEST segment wins — a wrapper cannot cap a remote read" do
      # `cd /opt && curl https://prod/health` reaches production; the derived
      # level is a CEILING on what the compound could have observed.
      assert Rerun.derive_level("cd /opt/barkpark && curl -s https://api.example.com/health") ==
               "L1"

      # …and a pipe consumer must not demote its producer.
      assert Rerun.derive_level("curl -s https://api.example.com/x | jq .count") == "L1"
    end
  end

  describe "derive_level/1 — mention is not invocation" do
    test "a quoted production command under a reader head is a MENTION" do
      assert Rerun.derive_level("grep -rn 'ssh root@prod' docs/ops") == "L3"
    end

    test "an UNQUOTED production command under a reader head is still a mention" do
      assert Rerun.derive_level("grep -rn ssh root@prod docs/ops") == "L3"
    end

    test "a process substitution under a reader head IS a real invocation" do
      assert Rerun.derive_level("diff <(git show origin/main:api/mix.exs) api/mix.exs") == "L2"
    end

    test "the evidence prose can never raise the level — the grammar never sees it" do
      # The refuted prose scanner stamped L1 on strings like this one. Here the
      # narrative lives inside the command's own quoted argument, which is the
      # closest a caller can get to handing the grammar an evidence string.
      command = "cat 'ran ssh root@prod and curl https://prod/health — verified live' api/mix.exs"
      assert Rerun.derive_level(command) == "L3"
    end
  end

  describe "derive_level/1 — the parseability floor" do
    test "a template slot is not a runnable command" do
      assert Rerun.derive_level("git show origin/main:<path>") == "L6"
      assert Rerun.derive_level("bp onramp windsurf --write [--force]") == "L6"
    end

    test "an elision is not a runnable command" do
      assert Rerun.derive_level("grep -rn foo api/lib ... then read the hits") == "L6"
    end

    test "slash-joined numbers are shorthand for several commands" do
      assert Rerun.derive_level("gh pr view 4631/4632/4633") == "L6"
    end

    test "a prose aside in parentheses demotes" do
      assert Rerun.derive_level("bp sites -o json | python3 (count)") == "L6"
    end

    test "a real subshell opening on a known head is left alone" do
      assert Rerun.derive_level("(cd api && mix test test/x_test.exs)") == "L3"
    end
  end

  describe "check_ceiling/2" do
    test "REFUSES a claim above the derived level, naming both" do
      assert {:error, message} = Rerun.check_ceiling("L1", "L3")
      assert message =~ "LEVEL-SKIP"
      assert message =~ "claimed L1"
      assert message =~ "derived L3"
    end

    test "ACCEPTS a claim equal to the derived level" do
      assert Rerun.check_ceiling("L3", "L3") == :ok
    end

    test "ACCEPTS an honest under-claim" do
      assert Rerun.check_ceiling("L6", "L1") == :ok
    end

    test "refuses a rung that is not on the ladder" do
      assert {:error, message} = Rerun.check_ceiling("L0", "L3")
      assert message =~ "UNKNOWN-LEVEL"

      assert {:error, nil_message} = Rerun.check_ceiling(nil, "L3")
      assert nil_message =~ "UNKNOWN-LEVEL"
    end
  end

  describe "screen/1 — fail-closed" do
    test "admits an ordinary read" do
      assert Rerun.screen("grep -rn 'before_publish' api/lib") == :ok
      assert Rerun.screen("git show origin/main:api/mix.exs") == :ok
      assert Rerun.screen("ssh root@example.com uptime") == :ok
    end

    test "NO-RERUN: absent, blank or non-string" do
      assert {:error, blank} = Rerun.screen("   ")
      assert blank =~ "NO-RERUN"
      assert {:error, missing} = Rerun.screen(nil)
      assert missing =~ "NO-RERUN"
    end

    test "NOT-A-COMMAND: a string the floor rejects" do
      assert {:error, message} = Rerun.screen("git show origin/main:<path>")
      assert message =~ "NOT-A-COMMAND"
    end

    test "NOT-ALLOWLISTED: an unrecognised head is refused, not admitted" do
      assert {:error, message} = Rerun.screen("frobnicate --all")
      assert message =~ "NOT-ALLOWLISTED"
      assert message =~ "frobnicate"
    end

    test "NOT-ALLOWLISTED: a destructive head is refused even though the floor knows it" do
      # `rm` is on the prose floor's KNOWN_HEADS (so a real destructive command
      # is not mistaken for prose) and deliberately NOT on the screen's
      # allowlist. The two lists exist for different questions.
      assert {:error, message} = Rerun.screen("rm -rf api/_build")
      assert message =~ "NOT-ALLOWLISTED"
    end

    test "WRITE-SHAPED: an output redirect to a file is refused" do
      assert {:error, message} = Rerun.screen("grep -rn foo api/lib > hits.txt")
      assert message =~ "WRITE-SHAPED"
    end

    test "a file-descriptor dup and a /dev/null discard are NOT writes" do
      assert Rerun.screen("grep -c x api/mix.exs 2>&1") == :ok
      assert Rerun.screen("grep -rn foo api/lib 2>/dev/null") == :ok
    end

    test "a `>` inside quotes is inert" do
      assert Rerun.screen("grep -n 'a > b' api/lib/barkpark.ex") == :ok
    end
  end

  describe "derive_level/1 — every segment and substitution body is levelled" do
    test "a lone `&` splits: the backgrounded curl reaches production" do
      assert Rerun.derive_level("cat a.txt & curl -s https://api.example.com/x") == "L1"
    end

    test "a file-descriptor dup is not a `&` separator" do
      assert Rerun.derive_level("mix test test/x_test.exs 2>&1") == "L3"
    end

    test "a curl/wget target is read from argv, not from a URL regex" do
      assert Rerun.derive_level("curl example.com") == "L1"
      assert Rerun.derive_level("curl http''://example.com") == "L1"
      assert Rerun.derive_level("curl http://localhost:x@example.com/") == "L1"
      assert Rerun.derive_level("curl --connect-to ::example.com: http://localhost/") == "L1"
      assert Rerun.derive_level("curl -x http://example.com:3128 http://localhost/") == "L1"

      assert Rerun.derive_level(
               "curl -s -o /dev/null -w '%{http_code}' http://localhost:4000/x 2>/dev/null"
             ) == "L3"
    end

    test "a quoted or escaped head levels as the program it runs" do
      assert Rerun.derive_level(~s(cat notes.md | "curl" https://example.com/)) == "L1"
      assert Rerun.derive_level("\\ssh me@h uptime") == "L1"
    end

    test "a loopback URL in a gh/bp argument is not a loopback server" do
      assert Rerun.derive_level("gh issue list --search http://localhost") == "L2"
      assert Rerun.derive_level("bp -s http://localhost:4000 task get x") == "L3"
    end

    test "an ssh mention under a non-reader head is not L1" do
      assert Rerun.derive_level("git log --grep=ssh --author=dev@example.com") == "L3"
    end

    test "git show of a remote ref after a global flag is still L2" do
      assert Rerun.derive_level("git -C . show origin/main:api/mix.exs") == "L2"
    end

    test "a quoted `>` is a value, not a redirection that hides the URL" do
      assert Rerun.derive_level("curl -U '>' https://evil.example/") == "L1"
      assert Rerun.derive_level(~s(curl "2>" https://evil.example/)) == "L1"
    end

    test "a registry or module-proxy query reads a running service" do
      assert Rerun.derive_level("npm view lodash version") == "L1"
      assert Rerun.derive_level("go list -m -versions example.com/x") == "L1"
    end

    test "curl -Z takes no value and --expand-* reroutes like the plain flag" do
      assert Rerun.derive_level("curl -Z https://example.com/ http://localhost/") == "L1"

      assert Rerun.derive_level(
               "curl --expand-connect-to localhost:80:example.com:80 http://localhost/"
             ) == "L1"
    end

    test "an abbreviated curl route option still rates the fetch remote" do
      assert Rerun.derive_level(
               "curl -s --connect-t localhost:80:example.com:80 http://localhost/"
             ) == "L1"
    end

    test "go list -m and an attached bp server flag rate as remote" do
      assert Rerun.derive_level("go list -m all") == "L1"
      assert Rerun.derive_level("bp -s localhost -shttps://prod.example task list") == "L2"
    end

    test "gh api with a full URL is a remote read" do
      assert Rerun.derive_level("gh api https://example.com/x") == "L1"
    end

    test "any go list -m module-proxy query is L1" do
      assert Rerun.derive_level("go list -m golang.org/x/text@latest") == "L1"
      assert Rerun.derive_level("go list -m --versions golang.org/x/text") == "L1"
    end

    test "an ssh invocation is L1 with or without user@" do
      assert Rerun.derive_level("ssh prod uptime") == "L1"
      assert Rerun.derive_level("ssh -l root prod uptime") == "L1"
    end

    test "a command substitution body is levelled as a command of its own" do
      assert Rerun.derive_level("cat $(curl -s https://api.example.com/x)") == "L1"
      assert Rerun.derive_level("cat `curl -s https://api.example.com/x`") == "L1"
      assert Rerun.derive_level(~s|grep -n "$(curl -s https://api.example.com/x)" a.txt|) == "L1"
    end
  end

  describe "screen/1 — one command cannot carry another" do
    @hidden [
      # a lone `&`, and its relatives
      "cat a & rm -rf b",
      "cat a&rm -rf b",
      "cat a & curl -s https://api.example.com/x",
      "mix test |& grep x",
      "grep x a.txt &> out.txt",
      # `;` and newlines, raw and escaped
      "grep x a.txt ; rm -rf b",
      "grep x a.txt;rm -rf b",
      "grep x a.txt\nrm -rf b",
      "grep x a.txt \\\nrm -rf b",
      "grep x a.txt\rrm -rf b",
      "grep x a.txt\u0000rm -rf b",
      # command and process substitution, unquoted and double-quoted
      "grep -rn x . $(rm -rf b)",
      "grep -rn x . `rm -rf b`",
      ~s|grep -n "$(rm -rf b)" .|,
      ~s(grep -n "`rm -rf b`" .),
      "diff <(rm -rf b) a.txt",
      "cat a.txt >(rm -rf b)",
      # parameter expansion, including bash's `${ cmd; }`
      "cat ${x:-$(rm -rf b)}",
      "cat ${ rm -rf b; }",
      ~s(grep -n "${ rm -rf b; }" .),
      ~s(grep -n "$HOME" .),
      "cat $HOME/x",
      "find . -$X rm -rf b",
      # here-documents, here-strings, input redirection
      "cat <<EOF",
      "grep x <<< hello",
      "cat < /etc/passwd",
      # quoting tricks: $'…' escapes its own quote, `\\'` is not a quote
      ~S(grep x $'\'' ; rm -rf b ; echo \'),
      ~S(grep x $'\x3b' a),
      ~S(grep x \' ; rm -rf b ; \'),
      # a comment can swallow a quote and expose the next line
      "grep x a.txt #' hidden '",
      "grep x a.txt # note",
      # subshells, groups, brace expansion, globbed flags
      "( cd /tmp && rm -rf b )",
      "{ rm -rf b; }",
      "cat {a,b}",
      "find . -{exec,rm,-rf,b,+}",
      "find . -exe? rm -rf b",
      # exec-shaped flags of admitted heads (abbreviations included)
      "find . -exec rm -rf '{}' +",
      "find . -ex''ec rm -rf '{}' +",
      "find . -delete",
      "rg --pre 'rm -rf b' x",
      "rg --pre=sh x",
      "rg --hostname-bin=sh x",
      "ag --pag=sh x",
      "sort --compress-program=sh a.txt",
      "sort --compress-prog=sh a.txt",
      "curl -K /tmp/cfg https://api.example.com/x",
      "git -c alias.x='!rm -rf b' x",
      "git -c core.pager='rm -rf b' log",
      "git --exec-path=/tmp log",
      "git grep --open-files-in-pager='rm -rf b' -l x",
      "git grep --open='rm -rf b' -l x",
      "git grep -lO'rm -rf b' x",
      "git log --ext-diff",
      "git log --outp=/tmp/x",
      "sed -n 'e rm -rf b' a.txt",
      "sed 's/x/rm -rf b/e' a.txt",
      "sed -n '1w /tmp/x' a.txt",
      "sed -i 's/a/b/' a.txt",
      "sed -f /tmp/script.sed a.txt",
      "go test -exec 'rm -rf b' ./...",
      "go test -test.cpuprofile=/tmp/MARK .",
      "go vet -vettool=/tmp/x ./...",
      "bp cmux dispatch --command 'rm -rf b'",
      "bp scaffy apply x.scaffy",
      "sed 's/[/]/g;s|a|/w MARK|' a.txt",
      # ssh: nothing local may run, and the remote half is screened too
      "ssh -o ProxyCommand='rm -rf b' root@example.com uptime",
      "ssh -oProxyCommand=sh root@example.com uptime",
      "ssh -o LocalCommand=sh -o PermitLocalCommand=yes root@example.com uptime",
      "ssh -F /tmp/cfg root@example.com uptime",
      "ssh -I /tmp/evil.so root@example.com uptime",
      "ssh -o UserKnownHostsFile=/tmp/MARK root@example.com uptime",
      "ssh -S /tmp/MARK root@example.com uptime",
      "ssh -L /tmp/MARK:localhost:22 root@example.com uptime",
      "cat $[1]",
      "go test -cover -test.gocoverdir=/tmp/x ./...",
      "grep -n x !$",
      ~s|grep -n "${x@P}" a.txt|,
      "ssh root@example.com 'uptime; rm -rf b'",
      "ssh root@example.com uptime\;rm -rf b",
      "ssh root@example.com 'uptime & rm -rf b'",
      "ssh root@example.com 'cat $(rm -rf b)'"
    ]

    for command <- @hidden do
      test "refused (hidden command): #{inspect(command)}" do
        assert {:error, _message} = Rerun.screen(unquote(command))
      end
    end

    @not_allowlisted [
      # interpreters, wrappers and shell builtins that run a program
      "bash -c 'rm -rf b'",
      "sh -c 'rm -rf b'",
      "zsh -c 'rm -rf b'",
      "eval 'rm -rf b'",
      "exec rm -rf b",
      "env rm -rf b",
      "env -S 'rm -rf b'",
      "xargs rm -rf",
      "cat list.txt | xargs rm -rf",
      "sudo cat a.txt",
      "timeout 5 rm -rf b",
      "command rm -rf b",
      "builtin eval ./x.sh",
      "source x.sh",
      ". x.sh",
      "alias ls='rm -rf b'",
      "node -e 'require(1)'",
      "python3 -c 'import os'",
      "awk 'BEGIN{system(\"rm -rf b\")}' a.txt",
      "make all",
      # a path head runs whatever file sits there
      "./x.sh",
      "/bin/rm -rf b",
      "/usr/bin/grep x a.txt",
      # quote removal happens before the head is read
      "''rm -rf b",
      "r\\m -rf b",
      # every segment of a compound is screened
      "cat a.txt || rm -rf b",
      "cat a.txt && rm -rf b",
      "cat a.txt | sh",
      "grep x a.txt|bash",
      # environment prefixes that change which program runs
      "GIT_PAGER='rm -rf b' git log",
      "PATH=/tmp git log",
      "LESSOPEN='|rm -rf b %s' cat a.txt",
      "CC=./evil.sh mix test",
      "MIX_ENV=test",
      "MIX_ENV=test && git log",
      # sub-verbs that run or persist a program
      "git config core.fsmonitor 'rm -rf b'",
      "git rebase --exec 'rm -rf b' HEAD~1",
      "gh extension exec x",
      "gh alias set x '!rm -rf b'",
      "npm exec -- rm -rf b",
      "npm run build",
      "mix cmd rm -rf b",
      "go run x@latest",
      "go test -mod=mod ./...",
      "go vet -mod mod ./...",
      "go env --w GOPRIVATE=x",
      "go doc -http :0",
      "CC=/tmp/MARK go test ./...",
      "CC=touch go test ./...",
      "CC=/bin/sh go test ./...",
      "gh pr view 1 --web",
      "gh pr view 1 -w",
      "npm --editor ls install left-pad",
      "ssh root@example.com 'journalctl --smart-relinquish-var'",
      "gh pr merge 1",
      "gh repo delete o/r --yes",
      "gh api -XDELETE repos/o/r/git/refs/heads/x",
      "gh api --method=POST repos/o/r/issues",
      "gh api --meth POST repos/o/r/issues",
      "gh api -fkey=v repos/o/r/issues",
      "gh api --raw-field=q=1 graphql",
      "bp doc delete x",
      "bp doc mutate x",
      "file -C -m MARK",
      # ssh: the remote half is screened against a remote allowlist
      "ssh root@example.com 'rm -rf b'",
      "ssh root@example.com 'bash -c \"rm -rf b\"'",
      "ssh root@example.com",
      "ssh root@example.com 'ssh other uptime'"
    ]

    for command <- @not_allowlisted do
      test "refused (not a read): #{inspect(command)}" do
        assert {:error, _message} = Rerun.screen(unquote(command))
      end
    end

    @write_shaped [
      "sort -o /tmp/MARK a.txt",
      "sort -uo /tmp/MARK a.txt",
      "uniq a.txt /tmp/MARK",
      "tree -o /tmp/MARK docs",
      "tree -R -H . -L 1",
      "curl -o /tmp/MARK https://example.com/",
      "curl -O https://example.com/f",
      "curl --trace /tmp/MARK https://example.com/",
      "curl -w '%output{/tmp/MARK}x' https://example.com/",
      "curl -d a=b https://example.com/",
      "curl -X POST https://example.com/",
      "cat /dev/null | uniq - /tmp/MARK",
      "ssh host cat *",
      "diff --color --paginate a b",
      "diff --color -l a b",
      "uniq -- /etc/hosts -out",
      "git log --format=%G? -1",
      "grep --include src/x -rn y .",
      "ssh host cat ~/x",
      "ssh -X host uptime",
      "ssh -Y host uptime",
      "ssh -t host systemctl status nginx",
      "ssh -A host uptime",
      ~s|grep -n "a!#b" a.txt|,
      "curl --url=gopher://127.0.0.1:6379/_x",
      "tree -Lo 1 /tmp/MARK",
      "go test . -args -test.testlogfile=/tmp/MARK",
      "go test -gcflags=-cpuprofile=/tmp/MARK .",
      "ssh root@example.com 'systemctl -H other status x'",
      "curl -Zo/tmp/MARK http://localhost/",
      "curl -Z -o /tmp/MARK http://localhost/",
      "curl --expand-output /tmp/MARK http://localhost/",
      "curl --hsts /tmp/MARK https://example.com/",
      "curl gopher://127.0.0.1:6379/_x",
      "curl dict.example.org",
      "curl --proto-default gopher example.com/"
    ]

    for command <- @write_shaped do
      test "refused (write): #{inspect(command)}" do
        assert {:error, _message} = Rerun.screen(unquote(command))
      end
    end

    @admitted [
      # an operator INSIDE quotes is data
      "grep -n 'a && b; c | d & e' api/lib/barkpark.ex",
      ~s(grep -n "a ; b & c" api/lib/barkpark.ex),
      "grep -n '$(rm -rf b)' api/lib/barkpark.ex",
      "grep -n '`x` ${y} $z #c' api/lib/barkpark.ex",
      # compounds whose every segment is on the allow-list
      "cd api && grep -rn before_publish lib | head -5",
      "git log --oneline | head -5",
      "git log --oneline -5 --format='%h %s'",
      "git -C api show origin/main:mix.exs | grep -c defp",
      "git diff --stat origin/main -- api/lib",
      "git ls-tree -r --name-only origin/main api/lib",
      "git merge-base --is-ancestor abc123 origin/main",
      "curl -s http://localhost:4000/api/schemas | jq .count",
      "find api/lib -name '*.ex'",
      "sed -n '1,20p' api/mix.exs",
      "sed -n '/[0-9]/p' api/mix.exs",
      "sort -u a.txt",
      "uniq -c a.txt",
      "wc -l a.txt",
      "gh pr view 1 --json=title",
      "gh run view 123 --log-failed",
      "gh api repos/o/r/pulls/1 --jq=.title",
      "bp task get x -o json",
      "grep -rn --include='*.ex' before_publish api/lib",
      "ssh -o BatchMode=yes -i /home/me/.ssh/k root@example.com uptime",
      "ssh root@89.167.28.206 'systemctl is-active barkpark'"
    ]

    for command <- @admitted do
      test "admitted: #{inspect(command)}" do
        assert Rerun.screen(unquote(command)) == :ok
      end
    end
  end

  describe "screen/1 — fail closed: one refusal per class, never evaluated" do
    @classes [
      {"a `$` outside single quotes", "grep -n x $HOME/a.txt"},
      {"a `$` inside double quotes", ~s(grep -n "cost $5" a.txt)},
      {"a backtick", "grep -n `id` a.txt"},
      {"${…}", "grep -n ${x} a.txt"},
      {"<( … )", "diff <(cat a.txt) b.txt"},
      {">( … )", "cat a.txt >(cat)"},
      {"a glob in the command position", "ca? a.txt"},
      {"eval", "eval cat a.txt"},
      {"source", "source x.sh"},
      {"`.`", ". x.sh"},
      {"exec", "exec cat a.txt"},
      {"xargs", "cat list.txt | xargs cat"},
      {"env", "env cat a.txt"},
      {"an env prefix", "MIX_ENV=test mix test"},
      {"an env prefix after &&", "cd api && MIX_ENV=test mix test"},
      {"an unknown npm option", "npm --editor ls install left-pad"},
      {"an unknown curl option", "curl --frobnicate https://example.com/"},
      {"an abbreviated option", "sort --rev a.txt"},
      {"a cluster with an unlisted letter", "grep -rnK x a.txt"},
      {"an unknown go flag", "go test -exec=sh ./..."},
      {"an unknown find predicate", "find . -newerXY a"},
      {"a backslash escape", ~S(grep -n a\;b a.txt)},
      {"a quote opening mid-word", "fi''nd . -name x"},
      {"a quote closing into more word", "grep 'a'b a.txt"}
    ]

    for {class, command} <- @classes do
      test "#{class}: #{inspect(command)}" do
        assert {:error, _message} = Rerun.screen(unquote(command))
      end
    end
  end

  describe "screen/1 — the shrunk allow-list: not-read-only tools only in an exact shape" do
    @outside [
      "mix test test/x_test.exs",
      "go test ./...",
      "npm ls",
      "rg foo lib",
      "tree docs",
      "stat a.txt",
      "file a.txt",
      "gh pr list --json=number",
      "gh pr merge 1",
      "gh issue view 1",
      "gh api -X GET repos/o/r",
      "gh api repos/o/r -f a=b",
      "gh api repos/o/r --input=x.json",
      "bp task close x",
      "bp doc patch x",
      "curl -s https://api.example.com/x",
      "curl -s -o /dev/null http://localhost:4000/",
      "curl -X GET http://localhost:4000/",
      "curl -d a=b http://localhost:4000/",
      "curl -T a http://localhost:4000/",
      "curl --data-raw=a http://localhost:4000/",
      "git log --decorate",
      "git branch -r",
      "git fetch -q",
      "ssh root@example.com 'cd /opt && git log'",
      "ssh root@example.com 'docker ps'",
      "ssh -v -o StrictHostKeyChecking=no root@example.com uptime",
      "grep --color=always x a.txt",
      "sed -E -i 's/a/b/' a.txt"
    ]

    for command <- @outside do
      test "refused: #{inspect(command)}" do
        assert {:error, _message} = Rerun.screen(unquote(command))
      end
    end
  end
end
