#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
MODE="auto"
SSH_PUBKEY="${SSH_PUBKEY:-}"

usage() {
    cat <<'EOF'
Uso: ./scripts/setup-home-server.sh [--docker | --native] [--pubkey "ssh-ed25519 ..."]

Despliega tu propio Kali remoto en una PC/servidor de casa (sin datacenter ni abrir puertos en tu router)
accesible desde la escuela o cualquier Wi-Fi usando Tailscale + SSH + Xpra.

Modos:
  --docker              Levanta un contenedor Kali persistente (ideal para servidores Debian/Ubuntu/Arch)
  --native              Configura SSH + Xpra + Tailscale directamente en una máquina que ya corre Kali
  --pubkey "<llave>"    Llave pública SSH del equipo cliente (tu CachyOS)
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --docker) MODE="docker"; shift ;;
        --native) MODE="native"; shift ;;
        --pubkey) SSH_PUBKEY="${2:?Falta la llave pública}"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Opción desconocida: $1" >&2; usage; exit 1 ;;
    esac
done

if [ "$MODE" = "auto" ]; then
    if grep -qi "^ID=kali" /etc/os-release 2>/dev/null; then
        MODE="native"
    else
        MODE="docker"
    fi
fi

echo "[1/4] Verificando Tailscale (acceso desde la escuela sin datacenter ni abrir puertos)..."
if ! command -v tailscale >/dev/null 2>&1; then
    echo "[*] Instalando Tailscale..."
    curl -fsSL https://tailscale.com/install.sh | sh
fi
sudo systemctl enable --now tailscaled

TAILSCALE_IP="$(tailscale ip -4 2>/dev/null | head -n1 || true)"
if [ -z "$TAILSCALE_IP" ]; then
    echo "[*] Inicia sesión en Tailscale en este servidor:"
    sudo tailscale up
    TAILSCALE_IP="$(tailscale ip -4 | head -n1)"
fi
echo "[+] IP de Tailscale de este servidor: ${TAILSCALE_IP}"

if [ "$MODE" = "native" ]; then
    echo "[2/4] Instalando xpra y OpenSSH en Kali..."
    sudo apt-get update
    sudo apt-get install -y openssh-server xpra xauth

    echo "[3/4] Configurando sshd solo en Tailscale (${TAILSCALE_IP}) con X11/TCP forwarding..."
    sudo bash -c "
cat >/etc/ssh/sshd_config.d/10-tailscale-kali.conf <<EOF
ListenAddress ${TAILSCALE_IP}
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
X11Forwarding yes
X11UseLocalhost yes
AllowTcpForwarding yes
GatewayPorts clientspecified
EOF
sshd -t
systemctl enable --now ssh
systemctl restart ssh
"
    if [ -n "$SSH_PUBKEY" ]; then
        mkdir -p "${HOME}/.ssh"
        chmod 700 "${HOME}/.ssh"
        grep -qxF "$SSH_PUBKEY" "${HOME}/.ssh/authorized_keys" 2>/dev/null || echo "$SSH_PUBKEY" >> "${HOME}/.ssh/authorized_keys"
        chmod 600 "${HOME}/.ssh/authorized_keys"
    fi

    echo "[4/4] ¡Listo! Desde tu CachyOS (en la escuela o cualquier red) ejecuta:"
    echo "    kali-target set-remote ${USER}@${TAILSCALE_IP} 22"
    echo "    kali-burp"
else
    echo "[2/4] Verificando Docker y Docker Compose..."
    if ! command -v docker >/dev/null 2>&1; then
        echo "[*] Instalando Docker..."
        curl -fsSL https://get.docker.com | sh
        sudo usermod -aG docker "$USER"
    fi
    sudo systemctl enable --now docker

    echo "[3/4] Preparando authorized_keys y .env para el contenedor Kali..."
    DOCKER_DIR="${REPO_DIR}/docker"
    AUTH_FILE="${DOCKER_DIR}/authorized_keys"
    if [ -n "$SSH_PUBKEY" ]; then
        printf '%s\n' "$SSH_PUBKEY" > "$AUTH_FILE"
    elif [ -f "${HOME}/.ssh/authorized_keys" ]; then
        cp "${HOME}/.ssh/authorized_keys" "$AUTH_FILE"
    else
        echo "[!] No se encontró llave SSH. Pasa --pubkey \"$(cat ~/.ssh/id_ed25519.pub)\" o coloca tu llave en ${AUTH_FILE}" >&2
        exit 1
    fi
    chmod 600 "$AUTH_FILE"
    echo "TAILSCALE_IP=${TAILSCALE_IP}" > "${DOCKER_DIR}/.env"

    echo "[4/4] Construyendo y levantando contenedor persistente kali-remote (${TAILSCALE_IP}:2222)..."
    sudo docker compose -f "${DOCKER_DIR}/docker-compose.yml" up -d --build

    echo ""
    echo "[+] ¡Kali remoto listo en tu servidor de casa (sin datacenter)!"
    echo "    Escuchando SOLO en Tailscale: ${TAILSCALE_IP}:2222"
    echo ""
    echo "Desde tu CachyOS (en la escuela o donde sea) ejecuta:"
    echo "    kali-target set-remote kali@${TAILSCALE_IP} 2222"
    echo "    kali-burp              # Burp Suite corre en tu casa, ventana y proxy en tu CachyOS"
    echo "    kali-tunnel socks      # Navega por tu red de casa / VPN con Firefox aislado"
fi
