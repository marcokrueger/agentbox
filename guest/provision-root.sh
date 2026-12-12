# Runs INSIDE the template build sandbox as root. Base tooling + unprivileged agent user.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get upgrade -y -qq >/dev/null
apt-get install -y -qq git curl ca-certificates gnupg build-essential python3 python3-venv \
  python3-pip pipx nodejs npm tmux jq unzip openssh-client less locales procps iproute2 \
  dnsutils netcat-openbsd ripgrep vim-tiny >/dev/null
# no sudo for agents: the sudo package is not installed at all; ensure agent has no privileged groups
id agent >/dev/null 2>&1 || useradd -m -s /bin/bash -c "coding agents" agent
usermod -G "" agent
chmod 750 /home/agent
command -v sudo && { echo "sudo present - removing"; apt-get purge -y -qq sudo; } || true
sed -i 's/^# *en_US.UTF-8/en_US.UTF-8/' /etc/locale.gen; locale-gen >/dev/null
cat > /etc/devvm-release <<R
TEMPLATE=${1:-tmpl-ubuntu-dev}
BASE_IMAGE=ubuntu:26.04 (OCI, docker.io/library/ubuntu)
BUILT=$(date -u +%FT%TZ)
R
echo provision-root-ok
