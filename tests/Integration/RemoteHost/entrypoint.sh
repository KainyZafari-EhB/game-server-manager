#!/bin/sh
# Authorized key comes from the AUTHORIZED_KEY env var; then start sshd and the Docker daemon.
echo "$AUTHORIZED_KEY" > /root/.ssh/authorized_keys
chmod 600 /root/.ssh/authorized_keys
/usr/sbin/sshd
exec dockerd-entrypoint.sh
