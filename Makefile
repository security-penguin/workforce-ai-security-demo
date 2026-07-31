# Workforce AI Security POV demo — operator entrypoint.
#
# TWO WAYS TO RUN:
#
#   1. Containerised (default, recommended) — no host tool installs. Build the toolbox once:
#          make toolbox-build
#      then use any target normally:  make check / make op-apply
#
#   2. Straight off your host — if you already have tofu, packer, genisoimage, python3+pyyaml
#      (and optionally shellcheck/gitleaks) on PATH:
#          make LOCAL=1 check
#          make LOCAL=1 op-apply
#      Add `LOCAL=1` to any target. `make doctor` tells you what is missing.
#
# Secrets are injected on the HOST by `op run` (1Password) and passed in by name — the container
# never sees your 1Password session. See README.md and secrets.op.env.example.

IMAGE     ?= workforce-ai-security-demo-toolbox:local
STACK_DIR := stack
OP_ENV    ?= secrets.op.env
DOCKER_FLAGS ?= -it
LOCAL     ?= 0

# ── Multiple demo VMs ─────────────────────────────────────────────────────────
# Each INSTANCE is an independent VM with its own OpenTofu workspace (its own state), so several can
# exist side by side - one per customer, or one each for two engineers.
#
#   make op-apply                                  # the default instance
#   make op-apply INSTANCE=acme   VM_ID=154        # a second VM, named ...-acme
#   make op-apply INSTANCE=globex VM_ID=155        # a third
#   make instances                                 # list what exists
#
# VM_ID must be unique across the whole Proxmox CLUSTER, so it is required for a named instance.
# VM_NAME defaults to <base>-<INSTANCE>; override it if you want a different display/host name.
INSTANCE ?= default
VM_ID    ?=
VM_NAME  ?=

ifeq ($(INSTANCE),default)
_INSTANCE_VARS  = $(if $(VM_NAME),-var vm_name=$(VM_NAME),) $(if $(VM_ID),-var vm_id=$(VM_ID),)
_REQUIRE_VM_ID  = @true
else
_INSTANCE_VARS  = -var vm_name=$(if $(VM_NAME),$(VM_NAME),workforce-ai-security-demo-$(INSTANCE)) -var vm_id=$(VM_ID)
_REQUIRE_VM_ID  = @test -n "$(VM_ID)" || { echo "ERROR: INSTANCE=$(INSTANCE) needs a cluster-unique VM_ID, e.g. make $@ INSTANCE=$(INSTANCE) VM_ID=154" >&2; exit 2; }
endif

# select-or-create this instance's workspace, so state never mixes between instances
_WS = tofu workspace select -or-create $(INSTANCE) >/dev/null

# Every target runs its command through $(RUNNER) -c '<cmd>', which works identically for
# `sh -c` (host) and `docker run ... --entrypoint sh` (container).
ifeq ($(LOCAL),1)
RUNNER = sh
else
RUNNER = docker run --rm $(DOCKER_FLAGS) \
	-v "$(PWD)":/work -w /work \
	-v "$(HOME)/.ssh":/root/.ssh:ro \
	-e TF_VAR_state_passphrase \
	-e TF_VAR_windows_admin_password \
	-e TF_VAR_cloudflare_api_token \
	-e TF_VAR_tailscale_oauth_client_id \
	-e TF_VAR_tailscale_oauth_client_secret \
	-e PROXMOX_VE_API_TOKEN \
	-e PKR_VAR_proxmox_token_id \
	-e PKR_VAR_proxmox_token_secret \
	-e PKR_VAR_admin_password \
	-e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY \
	-e TF_CLI_ARGS -e TF_CLI_ARGS_plan -e TF_CLI_ARGS_apply -e TF_CLI_ARGS_destroy \
	--entrypoint sh $(IMAGE)
endif

.DEFAULT_GOAL := help

.PHONY: help
help: ## Show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[36m%-22s\033[0m %s\n", $$1, $$2}'

.PHONY: toolbox-build
toolbox-build: ## Build the toolbox image (tofu, packer, genisoimage, python+yaml, shellcheck, gitleaks)
	docker build -t "$(IMAGE)" tools/

.PHONY: doctor
doctor: ## Check which tools are available (use with LOCAL=1 to check your host)
	@$(RUNNER) -c 'for t in tofu packer genisoimage python3 shellcheck gitleaks; do \
		if command -v $$t >/dev/null 2>&1; then printf "  ok      %s (%s)\n" "$$t" "$$(command -v $$t)"; \
		else printf "  MISSING %s\n" "$$t"; fi; done; \
		python3 -c "import yaml" 2>/dev/null && echo "  ok      python3 pyyaml" || echo "  MISSING python3 pyyaml (pip install pyyaml)"'

.PHONY: check
check: ## Repo gates: prompt library, drivers, validator unit tests, test-data validity, no hardcoded creds, ASCII PowerShell, shellcheck
	$(RUNNER) -c 'bash scripts/check.sh'

.PHONY: validate
validate: ## Credential-free syntax + format check
	$(RUNNER) -c 'cd $(STACK_DIR) && tofu init -backend=false >/dev/null && tofu validate && tofu fmt -check -recursive .'

.PHONY: plan
plan: ## Plan the stack (needs credentials — prefer `make op-plan`)
	$(_REQUIRE_VM_ID)
	$(RUNNER) -c 'cd $(STACK_DIR) && tofu init $(INIT_ARGS) && $(_WS) && tofu plan $(_INSTANCE_VARS)'

.PHONY: apply
apply: ## Apply the stack (needs credentials — prefer `make op-apply`)
	$(_REQUIRE_VM_ID)
	$(RUNNER) -c 'cd $(STACK_DIR) && tofu init $(INIT_ARGS) && $(_WS) && tofu apply $(_INSTANCE_VARS)'

.PHONY: rebuild
rebuild: ## Rebuild a demo VM from the golden template (cattle — destroys + recreates it)
	$(_REQUIRE_VM_ID)
	$(RUNNER) -c 'cd $(STACK_DIR) && tofu init $(INIT_ARGS) && $(_WS) && tofu apply -replace=proxmox_virtual_environment_vm.demo $(_INSTANCE_VARS)'

.PHONY: destroy
destroy: ## Tear a demo VM down
	$(_REQUIRE_VM_ID)
	$(RUNNER) -c 'cd $(STACK_DIR) && tofu init $(INIT_ARGS) && $(_WS) && tofu destroy $(_INSTANCE_VARS)'

.PHONY: instances
instances: ## List the demo VMs (OpenTofu workspaces) that exist
	@$(RUNNER) -c 'cd $(STACK_DIR) && tofu init $(INIT_ARGS) >/dev/null && tofu workspace list'

.PHONY: win-template-validate
win-template-validate: ## Syntax-check the Windows 11 Packer template (credential-free)
	$(RUNNER) -c 'cd packer/windows11-template && packer init . && packer validate -syntax-only .'

.PHONY: win-template-build
win-template-build: ## Build the Windows 11 golden template (needs PROXMOX_VE_API_TOKEN + staged ISOs)
	@test -n "$$PROXMOX_VE_API_TOKEN" || { echo "ERROR: PROXMOX_VE_API_TOKEN is unset. Export it as user@realm!token-id=uuid, or use 'make op-win-template-build' to inject it from 1Password." >&2; exit 2; }
	@test -f packer/windows11-template/windows11.auto.pkrvars.hcl || { echo "ERROR: packer/windows11-template/windows11.auto.pkrvars.hcl is missing. Copy windows11.auto.pkrvars.hcl.example to it and fill in your node + ISO details (see packer/windows11-template/README.md)." >&2; exit 2; }
	@echo "==> deriving Packer credentials from PROXMOX_VE_API_TOKEN; build admin password is throwaway (sysprep invalidates it)"
	PKR_VAR_proxmox_token_id="$${PROXMOX_VE_API_TOKEN%%=*}" \
	PKR_VAR_proxmox_token_secret="$${PROXMOX_VE_API_TOKEN#*=}" \
	PKR_VAR_admin_password="$${PKR_VAR_admin_password:-Build-$$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')-Tmp1!}" \
	$(RUNNER) -c 'cd packer/windows11-template && packer init . && packer validate . && packer build .'

.PHONY: shell
shell: ## Interactive shell in the toolbox
	$(RUNNER)

# ── With secrets injected from 1Password (recommended) ────────────────────────
.PHONY: op-plan op-apply op-rebuild op-destroy op-shell
op-plan:    ## plan with secrets from 1Password
	op run --env-file=$(OP_ENV) -- $(MAKE) plan
op-apply:   ## apply with secrets from 1Password
	op run --env-file=$(OP_ENV) -- $(MAKE) apply
op-rebuild: ## rebuild the VM with secrets from 1Password
	op run --env-file=$(OP_ENV) -- $(MAKE) rebuild
op-destroy: ## destroy with secrets from 1Password
	op run --env-file=$(OP_ENV) -- $(MAKE) destroy
op-shell:   ## toolbox shell with secrets from 1Password
	op run --env-file=$(OP_ENV) -- $(MAKE) shell

.PHONY: op-win-template-build
op-win-template-build: ## Build the golden template with secrets from 1Password
	op run --env-file=$(OP_ENV) -- $(MAKE) win-template-build
