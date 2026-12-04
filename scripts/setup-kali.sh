#!/usr/bin/env bash
set -euo pipefail

# Script pensado para ejecutarse dentro de la VM Kali (directamente o invocado por deploy.sh)
HOST_USER="${HOST_USER:-yurei}"
HOST_ALIAS="${HOST_ALIAS:-cachy}"
HOST_IP="${HOST_IP:-192.168.250.1}"
KALI_IP="${KALI_IP:-192.168.250.168}"
KALI_DNS="${KALI_DNS:-192.168.250.1 1.1.1.1}"

echo "[1/4] Habilitando SSH con X11Forwarding y AllowTcpForwarding en Kali..."
sudo bash -c "
set -euo pipefail
mkdir -p /etc/ssh/sshd_config.d
cat >/etc/ssh/sshd_config.d/10-host-bridge.conf <<'EOF'
X11Forwarding yes
X11UseLocalhost yes
AllowTcpForwarding yes
GatewayPorts clientspecified
PubkeyAuthentication yes
EOF
sshd -t
systemctl enable --now ssh
systemctl reload ssh
grep -q '${HOST_IP}' /etc/hosts || echo '${HOST_IP} ${HOST_ALIAS} cachyos' >> /etc/hosts
"

echo "[2/4] Generando llave SSH de Kali y perfil ~/.ssh/config hacia ${HOST_ALIAS} (${HOST_IP})..."
mkdir -p "${HOME}/.ssh"
chmod 700 "${HOME}/.ssh"
if [ ! -f "${HOME}/.ssh/id_ed25519" ]; then
    ssh-keygen -t ed25519 -N "" -f "${HOME}/.ssh/id_ed25519" -C "${USER}@$(hostname)"
fi

TMP_CFG="$(mktemp)"
if [ -f "${HOME}/.ssh/config" ]; then
    awk '
        /^# >>> kali-qemu-bridge >>>$/ { skip=1; next }
        /^# <<< kali-qemu-bridge <<<$/ { skip=0; next }
        !skip { print }
    ' "${HOME}/.ssh/config" > "$TMP_CFG"
fi

cat >> "$TMP_CFG" <<EOF
# >>> kali-qemu-bridge >>>
Host ${HOST_ALIAS} cachyos
    HostName ${HOST_IP}
    User ${HOST_USER}
    IdentityFile ~/.ssh/id_ed25519
    ForwardAgent yes
    ServerAliveInterval 15
    ServerAliveCountMax 3

# Ejemplo de salto: Kali -> Host -> Otro equipo
# Host destino-via-host
#     HostName 192.168.1.50
#     User usuario
#     ProxyJump ${HOST_ALIAS}
# <<< kali-qemu-bridge <<<
EOF

mv "$TMP_CFG" "${HOME}/.ssh/config"
chmod 600 "${HOME}/.ssh/config"

ssh-keyscan -H "${HOST_IP}" >> "${HOME}/.ssh/known_hosts" 2>/dev/null || true
sort -u "${HOME}/.ssh/known_hosts" -o "${HOME}/.ssh/known_hosts" 2>/dev/null || true

echo "[3/4] Configurando IP fija ${KALI_IP}/24 en NetworkManager..."
CURRENT_IP="$(ip -4 -br addr show | awk '/192\.168\.250\./{split($3,a,"/"); print a[1]; exit}')"
if [ "${CURRENT_IP}" != "${KALI_IP}" ]; then
    CON_NAME="$(nmcli -t -f NAME,TYPE con show --active | awk -F: '$2=="802-3-ethernet"{print $1; exit}')"
    if [ -n "${CON_NAME}" ]; then
        sudo nmcli con mod "${CON_NAME}" \
            ipv4.method manual \
            ipv4.addresses "${KALI_IP}/24" \
            ipv4.gateway "${HOST_IP}" \
            ipv4.dns "${KALI_DNS}"
        echo "[*] Aplicando nueva IP fija ${KALI_IP}/24 en '${CON_NAME}' (la sesión SSH actual puede reconectarse)..."
        nohup sudo sh -c "sleep 1 && nmcli con up '${CON_NAME}'" </dev/null >/dev/null 2>&1 &
    else
        echo "[!] No se detectó conexión ethernet activa en NetworkManager; configura ${KALI_IP}/24 manualmente." >&2
    fi
else
    echo "[+] Kali ya tiene la IP fija ${KALI_IP}."
fi

echo "[4/4] Llave pública de Kali (para autorizar en el host):"
echo "KALI_PUBKEY=$(cat "${HOME}/.ssh/id_ed25519.pub")"
