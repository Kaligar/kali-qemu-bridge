#!/usr/bin/env bash
set -euo pipefail

ssh-keygen -A

if [ -f /etc/kali-ssh/authorized_keys ]; then
    mkdir -p /home/kali/.ssh
    cp /etc/kali-ssh/authorized_keys /home/kali/.ssh/authorized_keys
    chown -R kali:kali /home/kali/.ssh
    chmod 700 /home/kali/.ssh
    chmod 600 /home/kali/.ssh/authorized_keys
fi

exec /usr/sbin/sshd -D -e
