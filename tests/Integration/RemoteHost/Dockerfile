# A simulated second host for integration tests: its own Docker daemon (docker-in-docker),
# an SSH server and PowerShell, reachable with PowerShell Remoting over SSH.
FROM docker:29-dind

ARG PWSH_VERSION=7.4.6
RUN apk add --no-cache openssh-server bash ca-certificates less ncurses-terminfo-base krb5-libs \
        libgcc libintl libssl3 libstdc++ tzdata userspace-rcu zlib icu-libs curl \
 && curl -fsSL -o /tmp/pwsh.tar.gz \
        "https://github.com/PowerShell/PowerShell/releases/download/v${PWSH_VERSION}/powershell-${PWSH_VERSION}-linux-musl-x64.tar.gz" \
 && mkdir -p /opt/microsoft/powershell \
 && tar zxf /tmp/pwsh.tar.gz -C /opt/microsoft/powershell \
 && chmod +x /opt/microsoft/powershell/pwsh \
 && ln -s /opt/microsoft/powershell/pwsh /usr/bin/pwsh \
 && rm /tmp/pwsh.tar.gz \
 && ssh-keygen -A \
 && printf '%s\n' 'PermitRootLogin prohibit-password' 'PasswordAuthentication no' \
        'Subsystem powershell /usr/bin/pwsh -sshs -NoLogo -NoProfile' >> /etc/ssh/sshd_config \
 && mkdir -p /root/.ssh && chmod 700 /root/.ssh

COPY entrypoint.sh /usr/local/bin/remote-host-entrypoint.sh
RUN chmod +x /usr/local/bin/remote-host-entrypoint.sh
EXPOSE 22
ENTRYPOINT ["/usr/local/bin/remote-host-entrypoint.sh"]
