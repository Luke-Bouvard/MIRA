# MIRA agent container: Ubuntu 24.04, PowerShell 7.6 LTS, Python for the snmpsim lab,
# Net-SNMP tools for PoC 1, and a default-deny egress firewall. Claude Code comes from the VS Code
# extension listed in devcontainer.json, which bundles its own binary and runs inside this container.
# For a reproducible image, pin the base by digest (FROM ...:ubuntu-24.04@sha256:<digest>).
# docker buildx imagetools inspect mcr.microsoft.com/devcontainers/base:ubuntu-24.04 shows the digest.
FROM mcr.microsoft.com/devcontainers/base:ubuntu-24.04

ARG USERNAME=vscode
# PowerShell 7.6 LTS, pinned. Hashes from the release's hashes.sha256 file.
ARG PWSH_VERSION=7.6.10
ARG PWSH_SHA256_X64=e261cabc91c78a9afe8d1e5f24731ab0d38204735ab2ec94b0af55102652e10d
ARG PWSH_SHA256_ARM64=439432cdecf4418413b9a8f547e3ab4d9b40e8e4258913ec3d15fc92c67a9235

RUN apt-get update \
    && export DEBIAN_FRONTEND=noninteractive \
    && apt-get install -y --no-install-recommends \
        aggregate ca-certificates curl dnsutils iproute2 ipset iptables iputils-ping jq less \
        libicu74 python3 python3-pip python3-venv snmp sudo unzip \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

RUN set -eux; \
    case "$(dpkg --print-architecture)" in \
        amd64) arch=x64; sha="${PWSH_SHA256_X64}" ;; \
        arm64) arch=arm64; sha="${PWSH_SHA256_ARM64}" ;; \
        *) echo "unsupported architecture"; exit 1 ;; \
    esac; \
    curl -fsSL -o /tmp/pwsh.tar.gz "https://github.com/PowerShell/PowerShell/releases/download/v${PWSH_VERSION}/powershell-${PWSH_VERSION}-linux-${arch}.tar.gz"; \
    echo "${sha}  /tmp/pwsh.tar.gz" | sha256sum -c -; \
    mkdir -p /opt/microsoft/powershell/7; \
    tar -xzf /tmp/pwsh.tar.gz -C /opt/microsoft/powershell/7; \
    chmod 0755 /opt/microsoft/powershell/7/pwsh; \
    ln -sf /opt/microsoft/powershell/7/pwsh /usr/bin/pwsh; \
    rm /tmp/pwsh.tar.gz; \
    pwsh -NoLogo -NoProfile -Command '$PSVersionTable.PSVersion.ToString()'

# Firewall script and allowlist live in the image, outside the workspace, so the agent cannot change them.
COPY init-firewall.sh /usr/local/bin/init-firewall.sh
COPY mira-fw-blocked.sh /usr/local/bin/mira-fw-blocked.sh
COPY allowed-domains.txt /usr/local/etc/mira/allowed-domains.txt
COPY sudoers-mira /etc/sudoers.d/mira

# The base image gives the user unrestricted passwordless sudo. Replace it with the narrow rules in sudoers-mira.
RUN rm -f "/etc/sudoers.d/${USERNAME}" \
    && chmod 0755 /usr/local/bin/init-firewall.sh /usr/local/bin/mira-fw-blocked.sh \
    && chmod 0644 /usr/local/etc/mira/allowed-domains.txt \
    && chmod 0440 /etc/sudoers.d/mira \
    && visudo -cf /etc/sudoers.d/mira \
    && ! grep -rqsE "NOPASSWD:\s*ALL" /etc/sudoers /etc/sudoers.d

# Persistent shell history (volume mounted at /commandhistory).
RUN mkdir -p /commandhistory && touch /commandhistory/.bash_history \
    && chown -R "${USERNAME}:${USERNAME}" /commandhistory \
    && echo 'export PROMPT_COMMAND="history -a" HISTFILE=/commandhistory/.bash_history' >> "/home/${USERNAME}/.bashrc"

# Claude Code config and login (volume mounted at ~/.claude). Docker gives a new volume the owner of
# the folder in the image, so the folder must exist and belong to the user, or the sign-in cannot be saved.
RUN mkdir -p "/home/${USERNAME}/.claude" \
    && chown "${USERNAME}:${USERNAME}" "/home/${USERNAME}/.claude" \
    && chmod 0700 "/home/${USERNAME}/.claude"

# GitHub CLI sign-in: ~/.config/gh points to /dev/shm/gh, which is in memory only and gone when the
# container stops. post-start.sh creates the folder and signs in from .env on every start, so the
# token is never written to the container's disk or to a Docker volume.
RUN mkdir -p "/home/${USERNAME}/.config" \
    && ln -sfn /dev/shm/gh "/home/${USERNAME}/.config/gh" \
    && chown -R -h "${USERNAME}:${USERNAME}" "/home/${USERNAME}/.config"

USER ${USERNAME}
