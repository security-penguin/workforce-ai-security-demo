# Toolbox for the Workforce AI Security POV demo repo.
#
# Everything `make` needs, pinned and sha256-verified over HTTPS:
#   tofu        - deploy the stack
#   packer      - build the Windows 11 golden template
#   genisoimage - build the payload ISO attached to the VM
#   python3+yaml - the demo drivers + scripts/check.sh
#   shellcheck  - shell linting in scripts/check.sh
#   gitleaks    - secret scan before you commit
#   openssh     - the Proxmox provider uploads snippets/ISOs over SSH
#
# Build it once:   make toolbox-build
# Then everything: make check / make op-apply / ...
#
# Prefer running tools straight off your host instead? Use `make LOCAL=1 <target>`.

FROM debian:trixie-slim

ARG OPENTOFU_VERSION=1.12.3
ARG OPENTOFU_SHA256=46b48c3438c65cf479fc076c9281422ffa2f493548d1e813d154c835c5986a08
ARG PACKER_VERSION=1.11.2
ARG PACKER_SHA256=ced13efc257d0255932d14b8ae8f38863265133739a007c430cae106afcfc45a
ARG SHELLCHECK_VERSION=0.11.0
ARG SHELLCHECK_SHA256=8c3be12b05d5c177a04c29e3c78ce89ac86f1595681cab149b65b97c4e227198
ARG GITLEAKS_VERSION=8.30.1
ARG GITLEAKS_SHA256=551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# Distro packages: genisoimage for the payload ISO, python3+yaml for the drivers/checks,
# openssh-client because the Proxmox provider uploads files over SSH, plus fetch/verify basics.
RUN apt-get update && apt-get install --no-install-recommends -y \
      ca-certificates curl unzip xz-utils git file \
      genisoimage openssh-client \
      python3 python3-yaml \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /tmp/install

# OpenTofu
RUN curl -fsSLO "https://github.com/opentofu/opentofu/releases/download/v${OPENTOFU_VERSION}/tofu_${OPENTOFU_VERSION}_linux_amd64.zip" \
 && echo "${OPENTOFU_SHA256}  tofu_${OPENTOFU_VERSION}_linux_amd64.zip" | sha256sum -c - \
 && unzip -q "tofu_${OPENTOFU_VERSION}_linux_amd64.zip" tofu -d /usr/local/bin \
 && chmod +x /usr/local/bin/tofu && rm -f ./*.zip

# Packer (golden-template build)
RUN curl -fsSLO "https://releases.hashicorp.com/packer/${PACKER_VERSION}/packer_${PACKER_VERSION}_linux_amd64.zip" \
 && echo "${PACKER_SHA256}  packer_${PACKER_VERSION}_linux_amd64.zip" | sha256sum -c - \
 && unzip -q "packer_${PACKER_VERSION}_linux_amd64.zip" packer -d /usr/local/bin \
 && chmod +x /usr/local/bin/packer && rm -f ./*.zip

# shellcheck
RUN curl -fsSLO "https://github.com/koalaman/shellcheck/releases/download/v${SHELLCHECK_VERSION}/shellcheck-v${SHELLCHECK_VERSION}.linux.x86_64.tar.xz" \
 && echo "${SHELLCHECK_SHA256}  shellcheck-v${SHELLCHECK_VERSION}.linux.x86_64.tar.xz" | sha256sum -c - \
 && tar -xJf "shellcheck-v${SHELLCHECK_VERSION}.linux.x86_64.tar.xz" \
 && install -m 0755 "shellcheck-v${SHELLCHECK_VERSION}/shellcheck" /usr/local/bin/shellcheck \
 && rm -rf ./*.tar.xz "shellcheck-v${SHELLCHECK_VERSION}"

# gitleaks
RUN curl -fsSLO "https://github.com/gitleaks/gitleaks/releases/download/v${GITLEAKS_VERSION}/gitleaks_${GITLEAKS_VERSION}_linux_x64.tar.gz" \
 && echo "${GITLEAKS_SHA256}  gitleaks_${GITLEAKS_VERSION}_linux_x64.tar.gz" | sha256sum -c - \
 && tar -xzf "gitleaks_${GITLEAKS_VERSION}_linux_x64.tar.gz" gitleaks \
 && install -m 0755 gitleaks /usr/local/bin/gitleaks \
 && rm -f ./*.tar.gz gitleaks

# Packer plugin cache must be writable for any UID (the container may run as your host user).
ENV PACKER_PLUGIN_PATH=/tmp/packer-plugins
WORKDIR /work

RUN tofu version && packer version && genisoimage --version 2>&1 | head -1 \
 && shellcheck --version | head -2 && gitleaks version && python3 -c 'import yaml; print("pyyaml ok")'

ENTRYPOINT ["/bin/sh"]
