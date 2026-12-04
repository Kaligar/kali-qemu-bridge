# kali-qemu-bridge

Despliegue automático e idempotente para conectar un host **Arch / CachyOS** con una VM de **Kali Linux en QEMU/KVM (`libvirt`)** mediante una red virtual interna estable (`192.168.250.0/24`), SSH bidireccional sin contraseñas, túneles automatizados (`autossh` / `sshuttle` / `ProxyJump`) y ejecución transparente de aplicaciones gráficas de Kali (Burp Suite, Wireshark, Firefox, etc.) en el escritorio del host.

## Características

- **Red virtual privada e invariable (`virbr0` en `192.168.250.0/24`)**: cambiar de Wi-Fi o de internet nunca altera las IPs internas (`Host: 192.168.250.1`, `Kali: 192.168.250.168`).
- **SSH endurecido en el host**: `sshd` escucha **únicamente** en `192.168.250.1:22` (no queda expuesto a Wi-Fi/LAN) y solo acepta autenticación por llave pública.
- **SSH bidireccional y saltos (`ProxyJump`)**:
  - `Host → Kali`: `ssh kali`
  - `Kali → Host`: `ssh cachy`
  - Saltos encadenados (`ssh -J kali ...` / `ssh -J cachy ...`).
- **Apps gráficas de Kali en el host**: `kali-run <app>` (por X11 Forwarding o `--xpra`) y `kali-burp` (túnel `autossh` en `127.0.0.1:8080` + ventana de Burp Suite corriendo en Kali + Firefox aislado ya apuntando al proxy).
- **Navegador preconfigurado sin FoxyProxy**: `kali-browser` abre un perfil aislado de Firefox ya configurado con SOCKS5 (DNS remoto activado, DoH desactivado y soporte para `localhost` remoto) o proxy HTTP/HTTPS de Burp, sin modificar tu navegador diario.
- **Gestor de túneles a la mano**: `kali-tunnel` para SOCKS5 (`-D`), túnel local (`-L`), túnel inverso (`-R`), salto doble (`-J`) y enrutado de subredes (`sshuttle`).

## Estructura del repositorio

```text
.
├── bin/
│   ├── kali-browser               # Abre Firefox aislado ya preconfigurado con el proxy SOCKS5/Burp
│   ├── kali-burp                  # Túnel autossh :8080 + Burp Suite remoto + Firefox preconfigurado
│   ├── kali-run                   # Ejecuta cualquier app GUI/CLI de Kali en el host
│   └── kali-tunnel                # Gestor rápido de túneles SSH/saltos + apertura automática de navegador
├── scripts/
│   ├── setup-host.sh              # Aprovisiona Arch/CachyOS (paquetes, libvirt, sshd, ~/.ssh)
│   └── setup-kali.sh              # Aprovisiona Kali (sshd X11/TCP, IP fija NM, llave inversa)
├── templates/                     # Plantillas XML de libvirt, sshd y ~/.ssh/config
├── config.env.example             # Variables configurables (IPs, usuarios, VM)
└── deploy.sh                      # Punto de entrada único para el despliegue
```

## Despliegue rápido

1. *(Opcional)* Personaliza IPs, nombre de VM o usuarios:
   ```bash
   cp config.env.example config.env
   $EDITOR config.env
   ```
   *(El archivo `config.env` está en `.gitignore` para no subir configuración local.)*

2. Asegúrate de tener SSH activo dentro de la VM de Kali la primera vez:
   ```bash
   sudo systemctl enable --now ssh
   ```

3. Ejecuta el despliegue automático desde el host:
   ```bash
   ./deploy.sh
   ```

   También puedes ejecutar cada fase por separado:
   ```bash
   ./deploy.sh --host-only
   ./deploy.sh --kali-only [IP_ACTUAL_DE_KALI]
   ```

## Comandos incluidos

```bash
# Abrir Burp Suite corriendo en Kali + túnel :8080 + Firefox aislado ya apuntando a Burp
kali-burp

# Abrir cualquier app GUI o CLI de Kali en tu escritorio
kali-run wireshark
kali-run firefox-esr
kali-run --xpra burpsuite

# Túneles y saltos (socks y jump abren Firefox preconfigurado automáticamente; usa --no-browser para solo túnel)
kali-tunnel socks 1080                      # Proxy SOCKS5 (-D 1080) + abre Firefox por Kali
kali-tunnel jump usuario@bastion 1081       # Salto Host -> Kali -> bastion + abre Firefox por el salto
kali-tunnel local 8080 127.0.0.1:8080       # Túnel local (-L)
kali-tunnel remote 9000 127.0.0.1:9000      # Túnel inverso (-R)
kali-tunnel vpn 10.10.0.0/16                # Enrutar subred completa con sshuttle
kali-tunnel list                            # Listar túneles activos
kali-tunnel stop                            # Detener túneles autossh

# Abrir manualmente Firefox aislado apuntando a un proxy ya abierto
kali-browser socks 1080
kali-browser socks 1081 http://127.0.0.1:8000
kali-browser burp 8080
kali-browser jump usuario@bastion 1081
```

## Seguridad

- Este repositorio **no contiene llaves privadas ni contraseñas**.
- Las llaves ED25519 se generan localmente durante el despliegue y están excluidas en `.gitignore`.
- Se recomienda cambiar la contraseña por defecto dentro de Kali (`passwd`) después del despliegue inicial.
