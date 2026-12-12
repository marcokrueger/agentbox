# Runs INSIDE a new project sandbox as root, once: unique identity.
set -eu
NAME=$1
[ -s /etc/machine-id ] || { cat /proc/sys/kernel/random/uuid | tr -d - > /etc/machine-id; }
echo "$NAME" > /etc/hostname
grep -q " $NAME\$" /etc/hosts || echo "127.0.1.1 $NAME" >> /etc/hosts
echo "PROJECT=$NAME" >> /etc/devvm-release
# ~/.local/bin (pipx, npm -g, claude) on PATH for interactive shells
grep -q 'HOME/.local/bin' /home/agent/.bashrc || echo 'case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) export PATH="$HOME/.local/bin:$PATH";; esac' >> /home/agent/.bashrc
echo "machine-id=$(cat /etc/machine-id)"
