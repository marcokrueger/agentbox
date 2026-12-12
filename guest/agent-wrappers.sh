#!/bin/bash
# Run as guest root from the trusted host checkout. Replace legacy PATH links
# atomically, including dangling links, without opening their target for writing.
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
[[ $EUID == 0 ]] || exit 1
dir=/usr/local/bin
tmp=$(mktemp "$dir/.agent-wrapper.XXXXXXXX")
trap 'rm -f -- "$tmp" "$tmp".*' EXIT
cat > "$tmp" <<'WRAPPER'
#!/bin/bash -p
# Agentbox CLI wrapper
if (( EUID == 0 )); then
  echo "Agent CLIs must run as agent. Use agentbox run, or runuser -u agent." >&2
  exit 126
fi
exec "/home/agent/.local/bin/${0##*/}" "$@"
WRAPPER
chmod 755 "$tmp"
for cli in claude codex agy; do
  dest=$dir/$cli
  if [[ ! -L $dest ]]; then
    if [[ -e $dest ]]; then
      if ! cmp -s "$tmp" "$dest"; then
        echo "Refusing to overwrite an unrelated file at $dest" >&2
        exit 1
      fi
      [[ $(stat -c %u:%a "$dest") == 0:755 ]] && continue
    fi
    [[ -x /home/agent/.local/bin/$cli ]] || continue
  fi
  ln -T "$tmp" "$tmp.$cli"
  mv -fT "$tmp.$cli" "$dest"
done
