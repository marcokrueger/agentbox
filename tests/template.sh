#!/bin/bash
# Exercise template selection and installation failures without sudo, KVM or a network.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export tmp
mkdir "$tmp/templates" "$tmp/bin"
ln -s "$PWD/guest" "$tmp/guest"
sed "s|^DNS=.*|DNS=$tmp/dns|;s|^TEMPLATES=.*|TEMPLATES=$tmp/templates|" bin/build-template.sh > "$tmp/bin/build-template.sh"
sudo() {
  if [[ $* == "-n /usr/local/lib/agentbox-guard" ]]; then
    [[ ! -e $tmp/no-guard ]]
    return
  fi
  [[ $1 == -n && $2 == -u && $3 == sandbox ]] || return 1
  shift 3
  case $1 in
    -H)
      [[ $2 == env && $3 == MSB_BACKEND=local && $4 == */msb ]] || return 1
      shift 4
      echo "$*" >> "$tmp/calls"
      case "$1 $2" in
        inspect*|"snapshot inspect") return 1 ;;
        "snapshot verify") [[ ! -e $tmp/bad ]] ;;
      esac ;;
    tee) cat >/dev/null ;;
    mktemp) mktemp -d "$tmp/stage.XXXXXXXX" ;;
    cat) echo 'fake archive'; [[ ! -f $tmp/copy-fail ]] ;;
    rm) return 0 ;;
    *) return 1 ;;
  esac
}
nproc() { echo 2; }
export -f sudo nproc
build() { bash "$tmp/bin/build-template.sh" "$@"; }
echo tmpl-ubuntu-dev > "$tmp/templates/current"
echo 1.1.1.1 > "$tmp/dns"
touch "$tmp/bad"
if build v2; then exit 1; fi
[[ $(cat "$tmp/templates/current") == tmpl-ubuntu-dev ]]
[[ ! -e $tmp/templates/tmpl-ubuntu-dev-v2.msb ]]
grep -qx 'rm tmpl-build-v2' "$tmp/calls"
grep -q -- '--cpus 1 ' "$tmp/calls"
grep -q 'tmpl-build-v2:/tmp/verify-codex.py' "$tmp/calls"
rm "$tmp/bad"
touch "$tmp/copy-fail"
if build v2; then exit 1; fi
[[ ! -e $tmp/templates/tmpl-ubuntu-dev-v2.msb && $(cat "$tmp/templates/current") == tmpl-ubuntu-dev ]]
if compgen -G "$tmp/templates/.build.*" >/dev/null; then exit 1; fi
rm "$tmp/copy-fail"
build v2
grep -q -- '--dns-nameserver 1.1.1.1' "$tmp/calls"
grep -q 'tmpl-build-v2:/tmp/install-antigravity.sh' "$tmp/calls"
grep -q 'runuser -u agent .*agy --version' "$tmp/calls"
grep -q 'snapshot verify tmpl-ubuntu-dev-v2' "$tmp/calls"
(cd "$tmp/templates" && sha256sum -c tmpl-ubuntu-dev-v2.msb.sha256)
[[ $(cat "$tmp/templates/current") == tmpl-ubuntu-dev-v2 ]]
[[ $(stat -c %a "$tmp/templates/current") == 644 && $(stat -c %a "$tmp/templates/tmpl-ubuntu-dev-v2.msb") == 444 ]]
if build v2; then exit 1; fi
# Corrupted payloads must be rejected before extraction.
curl() { echo invalid > agy.tar.gz; }
export -f curl
if HOME="$tmp" bash guest/install-antigravity.sh > "$tmp/log" 2>&1; then exit 1; fi
if (( EUID == 0 )); then
  grep -q 'non-root user' "$tmp/log"
else
  grep -q 'agy.tar.gz: FAILED' "$tmp/log"
fi
[[ ! -e $tmp/.local/bin/agy ]]

# Replace network, GPG and npm at their boundaries. Exercise the real signer,
# SHA-256 and provenance gates without executing a downloaded program.
if (( EUID != 0 )); then
  printf '#!/bin/sh\ntouch "$tmp/executed"\n' > "$tmp/payload"
  curl() {
    local file=${!#} checksum
    case $file in
      manifest.json)
        checksum=$(sha256sum "$tmp/payload")
        printf '{"version":"2.1.346","platforms":{"linux-x64":{"checksum":"%s"}}}' "${checksum%% *}" > "$file" ;;
      claude)
        cp "$tmp/payload" "$file"
        if [[ $failure == binary ]]; then echo corrupt >> "$file"; fi ;;
      *) touch "$file" ;;
    esac
  }
  gpg() {
    if [[ $failure == signer ]]; then echo '[GNUPG:] VALIDSIG wrong'
    else echo '[GNUPG:] VALIDSIG 31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE'; fi
  }
  sha512sum() { cat >/dev/null; }
  tar() { :; }
  node() {
    case $2 in
      install) [[ $* == *--ignore-scripts* ]] || return 1
               echo '{"packages":{}}' > package-lock.json ;;
      audit) echo '{"invalid":[],"missing":[],"verified":[]}' ;;
      *) return 1 ;;
    esac
  }
  export -f curl gpg sha512sum tar node
  export failure
  for failure in signer binary provenance; do
    if HOME="$tmp/$failure" bash guest/install-agents.sh > "$tmp/$failure.log" 2>&1; then exit 1; fi
    [[ ! -e $tmp/executed && ! -e $tmp/$failure/.local/bin/codex ]]
  done
  grep -q 'Unexpected Claude manifest signer' "$tmp/signer.log"
  grep -q 'claude: FAILED' "$tmp/binary.log"
  grep -q 'provenance check failed' "$tmp/provenance.log"
fi
echo PASS
