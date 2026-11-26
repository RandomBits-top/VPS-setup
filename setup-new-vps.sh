#!/usr/bin/env bash
set -euo pipefail

# --- CONFIGURATION ---
NEW_USER="${1:-}"
SSH_PUB_KEY="${2:-}"
CF_TUNNEL_TOKEN="${3:-}"
TIMEZONE="${4:-America/Vancouver}" # Optional 4th arg

if [[ $EUID -ne 0 ]]; then
   echo "Error: Run this script as root." >&2
   exit 1
fi

if [[ -z "$NEW_USER" || -z "$SSH_PUB_KEY" || -z "$CF_TUNNEL_TOKEN" ]]; then
    echo "Usage: $0 <username> \"<ssh_public_key>\" \"<cf_tunnel_token>\" [timezone]"
    exit 1
fi

echo "==> 1. Updating Debian 12 & installing baseline + operational packages..."
export DEBIAN_FRONTEND=noninteractive
apt-get update && apt-get full-upgrade -y
apt-get install -y --no-install-recommends \
    sudo ufw unattended-upgrades apt-listchanges \
    curl gnupg ca-certificates git jq htop ncdu tmux \
    systemd-timesyncd qemu-guest-agent
apt-get autoremove -y && apt-get clean

echo "==> 2. Setting timezone & enabling NTP clock sync..."
timedatectl set-timezone "$TIMEZONE"
systemctl enable --now systemd-timesyncd
systemctl enable --now qemu-guest-agent 2>/dev/null || true

echo "==> 3. Adding 1GB swap file & tuning memory for 1GB RAM VPS..."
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

echo "==> 4. Capping systemd-journald disk usage to 200MB..."
mkdir -p /etc/systemd/journald.conf.d
cat <<EOF > /etc/systemd/journald.conf.d/99-size.conf
[Journal]
SystemMaxUse=200M
RuntimeMaxUse=50M
EOF
systemctl restart systemd-journald

echo "==> 5. Creating sudo user '$NEW_USER' & installing SSH key..."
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

echo "==> 6. Installing cloudflared & registering tunnel service..."
mkdir -p --mode=0755 /usr/share/keyrings
curl -fsSL https://pkg.cloudflare.com/cloudflare-main.gpg | tee /usr/share/keyrings/cloudflare-main.gpg >/dev/null
echo 'deb [signed-by=/usr/share/keyrings/cloudflare-main.gpg] https://pkg.cloudflare.com/cloudflared bookworm main' | tee /etc/apt/sources.list.d/cloudflared.list
apt-get update && apt-get install -y cloudflared

if ! systemctl is-active --quiet cloudflared; then
    cloudflared service install "$CF_TUNNEL_TOKEN"
fi
systemctl enable --now cloudflared

echo "==> 7. Hardening SSH & binding strictly to localhost..."
cat <<EOF > /etc/ssh/sshd_config.d/99-hardening.conf
Port 22
ListenAddress 127.0.0.1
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

# Ensure traditional ssh service is used rather than socket activation
systemctl disable --now ssh.socket 2>/dev/null || true
systemctl enable ssh
sshd -t
systemctl restart ssh

echo "==> 8. Locking down UFW (zero inbound ports allowed)..."
ufw --force reset
ufw default deny incoming
ufw default allow outgoing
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
echo "DONE! Verify your tunnel shows 'HEALTHY' in Cloudflare Zero Trust,"
echo "then test SSH from your client before closing this root session."
echo "================================================================="
