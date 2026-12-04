#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Cargar configuración
# shellcheck source=/dev/null
source "${REPO_DIR}/config.env.example"
if [ -f "${REPO_DIR}/config.env" ]; then
    # shellcheck source=/dev/null
    source "${REPO_DIR}/config.env"
fi

HOST_USER="${HOST_USER:-$USER}"
MODE="all"
KALI_BOOTSTRAP_IP=""

usage() {
    cat <<'EOF'
Uso: ./deploy.sh [opciones]

Opciones:
  --all                                  Configura host y luego aprovisiona Kali local por SSH (defecto)
  --host-only                            Configura solo el host (CachyOS/Arch)
  --kali-only [IP]                       Aprovisiona solo la VM Kali local (detecta IP si se omite)
  --remote <user@IP_TAILSCALE> [puerto]  Conecta un Kali remoto en tu servidor de casa (sin datacenter)
  --home-server [--docker|--native]      Despliega el servidor Kali en casa con Tailscale
  -h, --help                             Muestra esta ayuda

Personalización:
  Copia config.env.example a config.env y ajusta IPs, usuarios o nombre de la VM.
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --all) MODE="all"; shift ;;
        --host-only) MODE="host"; shift ;;
        --kali-only)
            MODE="kali"
            if [ $# -gt 1 ] && [[ "$2" != --* ]]; then
                KALI_BOOTSTRAP_IP="$2"
                shift
            fi
            shift
            ;;
        --remote)
            MODE="remote"
            REMOTE_SPEC="${2:?Falta usuario@IP_TAILSCALE}"
            REMOTE_PORT="22"
            shift 2
            if [ $# -gt 0 ] && [[ "$1" != --* ]]; then
                REMOTE_PORT="$1"
                shift
            fi
            ;;
        --home-server)
            MODE="home-server"
            shift
            HOME_SERVER_ARGS=("$@")
            break
            ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Opción desconocida: $1" >&2; usage; exit 1 ;;
    esac
done

detect_kali_ip() {
    if [ -n "$KALI_BOOTSTRAP_IP" ]; then
        echo "$KALI_BOOTSTRAP_IP"
        return 0
    fi
    if timeout 2 bash -c "cat < /dev/null > /dev/tcp/${KALI_IP}/22" 2>/dev/null; then
        echo "$KALI_IP"
        return 0
    fi
    local lease_ip
    lease_ip="$(virsh -c qemu:///system net-dhcp-leases "$LIBVIRT_NET" 2>/dev/null \
        | awk '/ipv4/{split($5,a,"/"); print a[1]}' | tail -n1 || true)"
    if [ -n "$lease_ip" ]; then
        echo "$lease_ip"
        return 0
    fi
    return 1
}

provision_kali() {
    echo "=========================================="
    echo " Aprovisionando VM Kali (${VM_NAME})"
    echo "=========================================="

    if virsh -c qemu:///system dominfo "$VM_NAME" >/dev/null 2>&1; then
        if [ "$(virsh -c qemu:///system domstate "$VM_NAME")" != "running" ]; then
            echo "[*] Arrancando ${VM_NAME}..."
            virsh -c qemu:///system start "$VM_NAME"
            sleep 5
        fi
    fi

    local target_ip
    if ! target_ip="$(detect_kali_ip)"; then
        echo "[!] No se pudo detectar la IP de Kali. Asegúrate de que la VM esté encendida y ejecuta:" >&2
        echo "    sudo systemctl enable --now ssh   # dentro de Kali" >&2
        echo "    ./deploy.sh --kali-only <IP_DE_KALI>" >&2
        exit 1
    fi

    echo "[*] Conectando a ${KALI_USER}@${target_ip}..."
    if ! ssh -o BatchMode=yes -o ConnectTimeout=3 -i "${HOME}/.ssh/id_ed25519" "${KALI_USER}@${target_ip}" true 2>/dev/null; then
        echo "[*] Copiando tu llave pública a Kali (te pedirá la contraseña de '${KALI_USER}' una sola vez)..."
        ssh-copy-id -i "${HOME}/.ssh/id_ed25519.pub" "${KALI_USER}@${target_ip}"
    fi

    echo "[*] Copiando y ejecutando scripts/setup-kali.sh en Kali (te pedirá contraseña sudo de Kali)..."
    scp -i "${HOME}/.ssh/id_ed25519" "${REPO_DIR}/scripts/setup-kali.sh" "${KALI_USER}@${target_ip}:/tmp/setup-kali.sh"
    ssh -t -i "${HOME}/.ssh/id_ed25519" "${KALI_USER}@${target_ip}" \
        "chmod +x /tmp/setup-kali.sh && HOST_USER='${HOST_USER}' HOST_ALIAS='${HOST_ALIAS}' HOST_IP='${HOST_IP}' KALI_IP='${KALI_IP}' KALI_DNS='${KALI_DNS}' /tmp/setup-kali.sh; rc=\$?; rm -f /tmp/setup-kali.sh; exit \$rc"

    echo "[*] Esperando a que Kali responda en ${KALI_IP} para autorizar la llave inversa..."
    local kali_pub=""
    for _ in $(seq 1 25); do
        if kali_pub="$(ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=2 \
            -i "${HOME}/.ssh/id_ed25519" "${KALI_USER}@${KALI_IP}" "cat ~/.ssh/id_ed25519.pub" 2>/dev/null)"; then
            break
        fi
        sleep 1
    done

    if [ -n "$kali_pub" ]; then
        mkdir -p "${HOME}/.ssh"
        chmod 700 "${HOME}/.ssh"
        touch "${HOME}/.ssh/authorized_keys"
        chmod 600 "${HOME}/.ssh/authorized_keys"
        if ! grep -qxF "$kali_pub" "${HOME}/.ssh/authorized_keys"; then
            echo "$kali_pub" >> "${HOME}/.ssh/authorized_keys"
            echo "[+] Llave pública de Kali autorizada en ${HOME}/.ssh/authorized_keys"
        fi
    else
        echo "[!] No se pudo leer ~/.ssh/id_ed25519.pub desde ${KALI_IP}." >&2
        exit 1
    fi

    echo "[*] Verificando salto bidireccional en ${KALI_IP}..."
    if ssh -o BatchMode=yes -o ConnectTimeout=5 "$KALI_ALIAS" \
        "ssh -o BatchMode=yes '${HOST_ALIAS}' hostname" >/dev/null 2>&1; then
        echo "[+] Verificación completa: Host -> ${KALI_ALIAS} (${KALI_IP}) -> ${HOST_ALIAS} (${HOST_IP}) OK"
    else
        echo "[!] Revisa conectividad con: ssh ${KALI_ALIAS} 'ssh ${HOST_ALIAS} hostname'" >&2
    fi
}

case "$MODE" in
    host)
        bash "${REPO_DIR}/scripts/setup-host.sh"
        ;;
    kali)
        provision_kali
        ;;
    all)
        bash "${REPO_DIR}/scripts/setup-host.sh"
        provision_kali
        ;;
    remote)
        bash "${REPO_DIR}/bin/kali-target" set-remote "$REMOTE_SPEC" "$REMOTE_PORT"
        ;;
    home-server)
        bash "${REPO_DIR}/scripts/setup-home-server.sh" "${HOME_SERVER_ARGS[@]}"
        ;;
esac
