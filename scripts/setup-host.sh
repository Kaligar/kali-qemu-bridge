#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

# Cargar configuración
# shellcheck source=/dev/null
source "${REPO_DIR}/config.env.example"
if [ -f "${REPO_DIR}/config.env" ]; then
    # shellcheck source=/dev/null
    source "${REPO_DIR}/config.env"
fi

HOST_USER="${HOST_USER:-$USER}"
USER_HOME="$(getent passwd "$HOST_USER" | cut -d: -f6)"

run_root() {
    if [ "$(id -u)" -eq 0 ]; then
        "$@"
    elif command -v sudo >/dev/null 2>&1; then
        sudo "$@"
    else
        pkexec "$@"
    fi
}

render_template() {
    local src="$1"
    local dst="$2"
    sed \
        -e "s|__HOST_USER__|${HOST_USER}|g" \
        -e "s|__HOST_ALIAS__|${HOST_ALIAS}|g" \
        -e "s|__HOST_IP__|${HOST_IP}|g" \
        -e "s|__LIBVIRT_NET__|${LIBVIRT_NET}|g" \
        -e "s|__BRIDGE_NAME__|${BRIDGE_NAME}|g" \
        -e "s|__DHCP_START__|${DHCP_START}|g" \
        -e "s|__DHCP_END__|${DHCP_END}|g" \
        -e "s|__VM_NAME__|${VM_NAME}|g" \
        -e "s|__KALI_ALIAS__|${KALI_ALIAS}|g" \
        -e "s|__KALI_USER__|${KALI_USER}|g" \
        -e "s|__KALI_IP__|${KALI_IP}|g" \
        -e "s|__STATIC_HOST_LINE__|${STATIC_HOST_LINE:-}|g" \
        "$src" > "$dst"
}

upsert_managed_block() {
    local target="$1"
    local block_file="$2"
    local tmp
    tmp="$(mktemp)"
    if [ -f "$target" ]; then
        awk '
            /^# >>> kali-qemu-bridge >>>$/ { skip=1; next }
            /^# <<< kali-qemu-bridge <<<$/ { skip=0; next }
            !skip { print }
        ' "$target" > "$tmp"
    fi
    cat "$block_file" >> "$tmp"
    mv "$tmp" "$target"
}

echo "[1/5] Instalando paquetes necesarios en el host (Arch/CachyOS)..."
if command -v pacman >/dev/null 2>&1; then
    run_root pacman -S --needed --noconfirm \
        qemu-desktop virt-manager libvirt edk2-ovmf swtpm dnsmasq \
        openssh autossh xpra sshuttle remmina xorg-xauth
else
    echo "[!] Este instalador automático de paquetes soporta pacman (Arch/CachyOS)." >&2
    echo "    Instala manualmente: qemu, libvirt, virt-manager, openssh, autossh, xpra, sshuttle, remmina, xauth." >&2
fi

echo "[2/5] Habilitando libvirtd y permisos de grupo..."
run_root systemctl enable --now libvirtd
run_root usermod -aG libvirt "$HOST_USER"

echo "[3/5] Configurando red virtual '${LIBVIRT_NET}' (${HOST_IP}/24)..."
KALI_MAC=""
if virsh -c qemu:///system dominfo "$VM_NAME" >/dev/null 2>&1; then
    KALI_MAC="$(virsh -c qemu:///system domiflist "$VM_NAME" | awk '$2=="network"{print $5; exit}')"
fi

STATIC_HOST_LINE=""
if [ -n "$KALI_MAC" ]; then
    STATIC_HOST_LINE="      <host mac='${KALI_MAC}' name='${VM_NAME}' ip='${KALI_IP}'/>"
fi

NET_XML="$(mktemp)"
render_template "${REPO_DIR}/templates/libvirt-default-net.xml.tmpl" "$NET_XML"

run_root bash -c "
set -euo pipefail
virsh -c qemu:///system net-destroy '${LIBVIRT_NET}' 2>/dev/null || true
virsh -c qemu:///system net-define '${NET_XML}'
virsh -c qemu:///system net-autostart '${LIBVIRT_NET}'
virsh -c qemu:///system net-start '${LIBVIRT_NET}'
grep -q '${KALI_IP}' /etc/hosts || echo '${KALI_IP} ${KALI_ALIAS} ${VM_NAME}' >> /etc/hosts
"
rm -f "$NET_XML"

echo "[4/5] Configurando sshd solo en ${HOST_IP} (sin exponerlo al Wi-Fi/LAN)..."
SSHD_CONF="$(mktemp)"
SSHD_DROPIN="$(mktemp)"
render_template "${REPO_DIR}/templates/sshd-libvirt-only.conf.tmpl" "$SSHD_CONF"
render_template "${REPO_DIR}/templates/sshd-after-libvirt.conf.tmpl" "$SSHD_DROPIN"

run_root bash -c "
set -euo pipefail
install -Dm644 '${SSHD_CONF}' /etc/ssh/sshd_config.d/10-libvirt-only.conf
install -Dm644 '${SSHD_DROPIN}' /etc/systemd/system/sshd.service.d/after-libvirt.conf
ssh-keygen -A
sshd -t
systemctl daemon-reload
systemctl enable --now sshd.service
systemctl restart sshd.service
"
rm -f "$SSHD_CONF" "$SSHD_DROPIN"

echo "[5/5] Generando llave SSH, ~/.ssh/config y comandos en ~/.local/bin..."
mkdir -p "${USER_HOME}/.ssh" "${USER_HOME}/.local/bin"
chmod 700 "${USER_HOME}/.ssh"

if [ ! -f "${USER_HOME}/.ssh/id_ed25519" ]; then
    ssh-keygen -t ed25519 -N "" -f "${USER_HOME}/.ssh/id_ed25519" -C "${HOST_USER}@$(hostname)"
fi

SSH_BLOCK="$(mktemp)"
render_template "${REPO_DIR}/templates/host-ssh-config.tmpl" "$SSH_BLOCK"
upsert_managed_block "${USER_HOME}/.ssh/config" "$SSH_BLOCK"
chmod 600 "${USER_HOME}/.ssh/config"
rm -f "$SSH_BLOCK"

install -m 755 "${REPO_DIR}/bin/kali-run" "${USER_HOME}/.local/bin/kali-run"
install -m 755 "${REPO_DIR}/bin/kali-burp" "${USER_HOME}/.local/bin/kali-burp"
install -m 755 "${REPO_DIR}/bin/kali-tunnel" "${USER_HOME}/.local/bin/kali-tunnel"
install -m 755 "${REPO_DIR}/bin/kali-browser" "${USER_HOME}/.local/bin/kali-browser"
install -m 755 "${REPO_DIR}/bin/kali-target" "${USER_HOME}/.local/bin/kali-target"

echo "[+] Host configurado correctamente."
echo "    - Red virtual: ${HOST_IP}/24 (${BRIDGE_NAME})"
echo "    - sshd escuchando solo en ${HOST_IP}:22"
echo "    - Comandos instalados en ${USER_HOME}/.local/bin/{kali-run,kali-burp,kali-tunnel,kali-browser,kali-target}"
