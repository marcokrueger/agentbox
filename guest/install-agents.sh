#!/bin/bash
# Runs only in the clean build VM as agent. Never execute an unaudited download.
set -euo pipefail
[[ $EUID != 0 ]] || { echo "Run as agent" >&2; exit 1; }
scripts=$(cd "$(dirname "$0")" && pwd)
prefix="$HOME/.local"
mkdir -p "$prefix/bin"
export PATH="$prefix/bin:$PATH"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
fetch() { curl -q -fsSL --proto '=https' --retry 3 "$1" -o "$2"; }

echo "== Claude Code: authenticate the signed release before installing"
version=2.1.346
release=https://downloads.claude.ai/claude-code-releases/$version
fingerprint=31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE
export GNUPGHOME="$work/gnupg"
mkdir -m 700 "$GNUPGHOME"
fetch https://downloads.claude.ai/keys/claude-code.asc claude.asc
gpg --batch --quiet --import claude.asc
fetch "$release/manifest.json" manifest.json
fetch "$release/manifest.json.sig" manifest.json.sig
# Match the actual signature's primary key, even if the key file contains several keys.
gpg --batch --no-auto-key-retrieve --status-fd=1 --verify manifest.json.sig manifest.json > signature
awk -v key="$fingerprint" '$2=="VALIDSIG" && $NF==key {good=1} END {exit !good}' signature ||
  { echo "Unexpected Claude manifest signer" >&2; exit 1; }
unset GNUPGHOME
checksum=$(jq -er --arg v "$version" 'select(.version==$v) | .platforms["linux-x64"].checksum | select(test("^[a-f0-9]{64}$"))' manifest.json)
fetch "$release/linux-x64/claude" claude
printf '%s  claude\n' "$checksum" | sha256sum -c -
install -Dm755 claude "$prefix/share/claude/versions/$version"
ln -s "$prefix/share/claude/versions/$version" "$prefix/bin/claude"

echo "== Codex: verify registry signatures and SLSA provenance for both packages"
# Ubuntu's npm 9.2 predates provenance verification. Pin the temporary verifier.
fetch https://registry.npmjs.org/npm/-/npm-11.21.3.tgz npm.tgz
echo 'e427fe8c4f9772d6e11ffce338ea970be8adcbb79e73f4e4938425dfcb5feb0fb586da76c183c7984e1cd51d44b370d8db6ec0735e3e48bae5609c2406271b4e  npm.tgz' | sha512sum -c -
tar -xzf npm.tgz
verifier="$work/package/bin/npm-cli.js"
version=0.177.3
mkdir codex-install
cd codex-install
echo '{"private":true}' > package.json
node "$verifier" install --ignore-scripts --install-strategy=nested --no-fund --no-audit --save-exact "@openai/codex@$version"
node "$verifier" audit signatures --include-attestations --json > audit.json
python3 -I "$scripts/verify-codex.py" "$version"
# Promote the exact audited tree, with no second registry resolution.
npm config set prefix "$prefix"
mkdir -p "$prefix/lib/node_modules/@openai"
mv -T node_modules/@openai/codex "$prefix/lib/node_modules/@openai/codex"
ln -s ../lib/node_modules/@openai/codex/bin/codex.js "$prefix/bin/codex"
npm cache clean --force >/dev/null 2>&1 || true

echo "== Google Antigravity CLI"
bash "$scripts/install-antigravity.sh"
cd "$HOME"
echo "== Versions"
node --version; npm --version; python3 --version; git --version; tmux -V
claude --version; codex --version; agy --version
