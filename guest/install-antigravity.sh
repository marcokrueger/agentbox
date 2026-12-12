#!/bin/bash
# Run as the guest's agent user. Pin the Linux x64 archive and SHA-512 from
# Google's linux_amd64.json manifest (https://antigravity.google/cli/install.sh).
set -euo pipefail
version=1.5.30
url="https://storage.googleapis.com/antigravity-public/antigravity-cli/$version-6546581994995712/linux-x64/cli_linux_x64.tar.gz"
digest=de52a594377781005cf96e28736e15f9e198abec6c473a366ada3c96072798d37a6327c8af4e6297e9bada5f3a1419c686588d85d09ac59a38335525d99dc868
bin="$HOME/.local/bin"
[[ $EUID != 0 && $(uname -sm) == 'Linux x86_64' ]] || {
  echo "Antigravity requires a non-root user on Linux x86_64" >&2
  exit 1
}
if [[ -e $bin/agy || -L $bin/agy ]]; then
  echo "Keeping existing Antigravity CLI at $bin/agy"
  exec "$bin/agy" --version
fi
mkdir -p "$bin"
stage=$(mktemp -d "$bin/.agy-install.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
cd "$stage"
curl -q -fsSL --proto '=https' --retry 3 "$url" -o agy.tar.gz
printf '%s  agy.tar.gz\n' "$digest" | sha512sum -c -
tar -xOzf agy.tar.gz antigravity > agy
chmod 755 agy
[[ $(./agy --version) == "$version" ]] || { echo "Antigravity version mismatch" >&2; exit 1; }
mv -nT agy "$bin/agy"
echo "Installed Antigravity CLI $version at $bin/agy"
