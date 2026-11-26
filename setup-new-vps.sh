#!/usr/bin/env bash
set -euo pipefail

# --- CONFIGURATION ---
NEW_USER="${1:-}"
SSH_PUB_KEY="${2:-}"
TIMEZONE="${3:-America/Vancouver}" # Optional 3rd arg

if [[ $EUID -ne 0 ]]; then
   echo "Error: Run this script as root." >&2
   exit 1
fi

if [[ -z "$NEW_USER" || -z "$SSH_PUB_KEY" ]]; then
    echo "Usage: $0 <username> \"<ssh_public_key>\" [timezone]"
    exit 1
fi

echo "==> 1. Updating Debian 12 & installing baseline packages (including wget & joe)..."
export DEBIAN_FRONTEND=noninteractive
apt-get update && apt-get full-upgrade -y
apt-get install -y --no-install-recommends \
    sudo ufw unattended-upgrades apt-listchanges \
    curl wget joe gnupg ca-certificates git jq htop ncdu tmux \
    systemd-timesyncd qemu-guest-agent
apt-get autoremove -y && apt-get clean

echo "==> 2. Configuring joe editor (-nobackups)..."
if [[ -f /etc/joe/joerc ]]; then
    sed -i 's/^[[:space:]]*-nobackups/-nobackups/' /etc/joe/joerc
fi

echo "==> 3. Setting timezone & enabling NTP clock sync..."
timedatectl set-timezone "$TIMEZONE"
systemctl enable --now systemd-timesyncd
systemctl enable --now qemu-guest-agent 2>/dev/null || true

echo "==> 4. Adding 1GB swap file & tuning sysctl for 1GB RAM VPS..."
if ! swapon --show | grep -q '/swapfile'; then
    fallocate -l 1G /swapfile
    chmod 600 /swapfile
    mkswap /swapfile
    swapon /swapfile
    echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi

cat <<EOF > /etc/sysctl.d/99-hardening.conf
# Swap & cache tuning for 1GB RAM
vm.swappiness = 10
vm.vfs_cache_pressure = 50

# Network stack hardening
net.ipv4.tcp_syncookies = 1
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv6.conf.all.accept_redirects = 0
net.ipv6.conf.default.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.default.send_redirects = 0
net.ipv4.conf.all.accept_source_route = 0
net.ipv6.conf.all.accept_source_route = 0
net.ipv4.icmp_echo_ignore_broadcasts = 1
EOF
sysctl --system >/dev/null

echo "==> 5. Capping systemd-journald disk usage to 200MB..."
mkdir -p /etc/systemd/journald.conf.d
cat <<EOF > /etc/systemd/journald.conf.d/99-size.conf
[Journal]
SystemMaxUse=200M
RuntimeMaxUse=50M
EOF
systemctl restart systemd-journald

echo "==> 6. Creating sudo user '$NEW_USER' & installing SSH key..."
if ! id "$NEW_USER" &>/dev/null; then
    adduser --disabled-password --gecos "" "$NEW_USER"
fi
usermod -aG sudo "$NEW_USER"

echo "Set a strong password for '$NEW_USER' (used for sudo prompts):"
passwd "$NEW_USER"

USER_HOME=$(eval echo "~$NEW_USER")
mkdir -p "$USER_HOME/.ssh"
chmod 700 "$USER_HOME/.ssh"
echo "$SSH_PUB_KEY" > "$USER_HOME/.ssh/authorized_keys"
chmod 600 "$USER_HOME/.ssh/authorized_keys"
chown -R "$NEW_USER:$NEW_USER" "$USER_HOME/.ssh"

echo "==> 7. Hardening SSH daemon..."
cat <<EOF > /etc/ssh/sshd_config.d/99-hardening.conf
Port 22
PermitRootLogin no
PasswordAuthentication no
PermitEmptyPasswords no
ChallengeResponseAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
AuthenticationMethods publickey
AllowUsers $NEW_USER
X11Forwarding no
AllowAgentForwarding no
AllowTcpForwarding no
MaxAuthTries 3
MaxSessions 3
LoginGraceTime 20
ClientAliveInterval 300
ClientAliveCountMax 2
KexAlgorithms sntrup761x25519-sha512@openssh.com,curve25519-sha256,curve25519-sha256@libssh.org
Ciphers chacha20-poly1305@openssh.com,aes256-gcm@openssh.com
MACs hmac-sha2-512-etm@openssh.com,hmac-sha2-256-etm@openssh.com
HostKeyAlgorithms ssh-ed25519
EOF

systemctl disable --now ssh.socket 2>/dev/null || true
systemctl enable ssh
sshd -t
systemctl restart ssh

echo "==> 8. Enabling UFW (temporarily allowing SSH until 02-cloudflared.sh runs)..."
ufw --force reset
ufw default deny incoming
ufw default allow outgoing
ufw allow 22/tcp comment 'Temporary SSH before Cloudflare Tunnel'
ufw --force enable

echo "==> 9. Configuring automatic security updates & scheduled 03:30 reboots..."
cat <<EOF > /etc/apt/apt.conf.d/20auto-upgrades
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
EOF

cat <<EOF > /etc/apt/apt.conf.d/51unattended-upgrades-local
Unattended-Upgrade::Remove-Unused-Kernel-Packages "true";
Unattended-Upgrade::Remove-Unused-Dependencies "true";
Unattended-Upgrade::Automatic-Reboot "true";
Unattended-Upgrade::Automatic-Reboot-Time "03:30";
EOF

echo "================================================================="
echo "STAGE 1 COMPLETE!"
echo "Verify 'grep ^-nobackups /etc/joe/joerc' and run 02-cloudflared.sh next."
echo "================================================================="
