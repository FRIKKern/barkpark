#!/usr/bin/env bash
# Match literal shell variables and Markdown backticks before running any probe.
# shellcheck disable=SC2016
# Run the guides' checks with real curl and default Bash pipeline behavior.
set -eu
cd "$(dirname "$0")/.."

check_probe() {
  local guide=$1 url=$2 flags=${3:--fsS} command status output
  local expected="curl $flags $url"
  local old="$expected | head -c 200"

  # Include the inline TLS check. Interactive zsh can pass trailing comments to curl.
  command=$(sed -E 's/^[0-9]+\. `(curl [^`]+)`.+$/\1/' "$guide" |
    grep -Fx -e "$expected" -e "$old" || true)

  # Only allow the literal probe and its previous form into the shell.
  case "$command" in
    "$expected"|"$old") ;;
    *) echo "$guide: missing or unexpected curl check for $url" >&2; exit 1 ;;
  esac

  # Disallow HTTP and HTTPS so curl exits 1 without connecting.
  status=0
  output=$(D=your-domain.example TOKEN=placeholder bash +o pipefail -c \
    "curl -q --proto '=file' ${command#curl }" 2>&1) || status=$?
  if [ "$status" -ne 1 ]; then
    echo "$guide: $url returned $status instead of curl's exit code 1" >&2
    exit 1
  fi
  if [[ "$output" != *"curl: (1)"* ]]; then
    echo "$guide: $url did not show curl's error" >&2
    exit 1
  fi
}

check_probe docs/setup/SETUP.md localhost:4000/status.json
check_probe docs/setup/SETUP.md localhost:4000/api/schemas
check_probe docs/setup/SETUP.md 'localhost:4000/v1/schemas/production -H "Authorization: Bearer ${TOKEN:?Set TOKEN first}"'
check_probe docs/setup/QUICKSTART.md localhost:4000/api/schemas

check_probe docs/ops/adding-a-domain.md '"https://$D/v1/data/query/production/post?perspective=published"'
check_probe docs/ops/adding-a-domain.md https://your-domain.example/v1/data/query/production/post -fsSI
check_probe docs/ops/adding-a-domain.md '"https://$D/studio"' -fsSI
check_probe docs/ops/vercel-dns-connect.md '"https://$D/"' -fsSI
check_probe docs/ops/vercel-dns-connect.md '"https://www.$D/"' -fsSI
check_probe docs/ops/vercel-dns-connect.md '"https://$D/api/find?q=test"'

# Check the copyable blocks in both formats, including the order of the probes.
node <<'NODE'
const assert = require('node:assert/strict')
const { readFileSync } = require('node:fs')
const { execFileSync } = require('node:child_process')
const checks = block => /^(?:curl |\($|bp (?:whoami|capabilities|version)|D=|dig |echo \| openssl )/m.test(block)
for (const [name, count] of Object.entries({
  'setup/SETUP': 3,
  'setup/QUICKSTART': 5,
  'ops/adding-a-domain': 3,
  'ops/vercel-dns-connect': 8,
})) {
  const slug = name.toLowerCase().replace('/', '-')
  const markdown = readFileSync('docs/' + name + '.md', 'utf8')
  const paper = require('./.demo-content/repo-papers/' + slug + '.json')
  const examples = Array.from(markdown.matchAll(/^```(?:ba)?sh\n([\s\S]+?)\n```$/gm), match => match[1]).filter(checks)
  const copies = paper.blocks.filter(b => b.type === 'code').map(b => b.value).filter(checks)
  assert.equal(examples.length, count, name)
  assert.deepEqual(copies, examples, slug)
  for (const block of examples) {
    execFileSync('bash', ['-n'], { input: block })
    assert.doesNotMatch(block, /#/, name)
    if (!block.startsWith('(')) assert.doesNotMatch(block, /\n/, name)
  }

  // Compare the troubleshooting and TLS checks written inline, too.
  const inline = [...markdown.matchAll(/`(curl -[^`]+)`/g)].map(match => match[1])
  const paperInline = paper.blocks.flatMap(block => block.content ?? block.items?.flat() ?? [])
    .filter(node => node.marks?.includes('code') && node.value.startsWith('curl -'))
    .map(node => node.value)
  assert.deepEqual(paperInline, inline, slug)
  if (name === 'setup/SETUP') assert.deepEqual(inline, [examples[0]])
  if (name === 'setup/QUICKSTART') {
    // Only inspect the pipeline. Never download or run the installer.
    assert.match(examples[0], /^\(\nset -o pipefail \|\| exit 1\ncurl -fsSL https:\/\/[\w.-]+\/FRIKKern\/barkpark\/main\/scripts\/install-cli\.sh \| sh\n\)$/)
    assert.deepEqual(examples.slice(1, 4), [
      'bp version',
      'bp whoami',
      'bp capabilities -o json',
    ])
  }
  if (name.startsWith('ops/')) assert.equal(examples[0], 'D=your-domain.example')
  if (name === 'ops/adding-a-domain') {
    const studio = examples.indexOf('curl -fsSI "https://$D/studio"')
    assert.equal(studio, 2)
    const paragraph = markdown.split('\n\n```bash\n' + examples[studio])[0].split('\n\n').pop()
    const index = paper.blocks.findIndex(b => b.type === 'code' && b.value === examples[studio])
    const copy = paper.blocks[index - 1].content.map(t => t.value).join('')
    assert.equal(copy, paragraph.replace(/`/g, '').replace(/\n/g, ' '))
    assert.match(copy, /Without a session, expect HTTP 302 from \/studio/)
    assert.ok(copy.includes('Location') && copy.includes('/w/default/p/default/d/production/studio'))
  }
}
NODE
