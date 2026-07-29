# Workforce AI Security POV demo — operator entrypoint.
#
# Everything runs inside a pinned toolbox container so you do not need tofu/packer/genisoimage on the
# host. Secrets are injected on the HOST by `op run` (1Password) and forwarded into the container by
# name — the container never sees your 1Password session. See README.md.

IMAGE ?= ghcr.io/hashicorp/terraform:latest   # override with your own toolbox image (see README)
STACK_DIR := stack
OP_ENV    ?= secrets.op.env
DOCKER_FLAGS ?= -it

# Forward only the env vars the stack needs. Values stay on the host; only names are listed here.
RUN_IN_CONTAINER = docker run --rm $(DOCKER_FLAGS) \
	-v "$(PWD)":/work -w /work \
	-e TF_VAR_state_passphrase \
	-e TF_VAR_windows_admin_password \
	-e TF_VAR_cloudflare_api_token \
	-e TF_VAR_tailscale_oauth_client_id \
	-e TF_VAR_tailscale_oauth_client_secret \
	-e PROXMOX_VE_API_TOKEN \
	-e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY \
	--entrypoint sh $(IMAGE)

.DEFAULT_GOAL := help

.PHONY: help
help: ## Show this help
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[36m%-22s\033[0m %s\n", $$1, $$2}'

.PHONY: check
check: ## Repo gates: prompt library, drivers, no hardcoded creds, ASCII PowerShell, shellcheck
	$(RUN_IN_CONTAINER) -c 'bash scripts/check.sh'

.PHONY: validate
validate: ## Credential-free syntax + format check
	$(RUN_IN_CONTAINER) -c 'cd $(STACK_DIR) && tofu init -backend=false >/dev/null && tofu validate && tofu fmt -check -recursive .'

.PHONY: plan
plan: ## Plan the stack (needs credentials — prefer `make op-plan`)
	$(RUN_IN_CONTAINER) -c 'cd $(STACK_DIR) && tofu init $(INIT_ARGS) && tofu plan'

.PHONY: apply
apply: ## Apply the stack (needs credentials — prefer `make op-apply`)
	$(RUN_IN_CONTAINER) -c 'cd $(STACK_DIR) && tofu init $(INIT_ARGS) && tofu apply'

.PHONY: rebuild
rebuild: ## Rebuild the demo VM from the golden template (cattle — destroys + recreates it)
	$(RUN_IN_CONTAINER) -c 'cd $(STACK_DIR) && tofu init $(INIT_ARGS) && tofu apply -replace=proxmox_virtual_environment_vm.demo'

.PHONY: destroy
destroy: ## Tear the demo VM (and its Cloudflare edge) down
	$(RUN_IN_CONTAINER) -c 'cd $(STACK_DIR) && tofu init $(INIT_ARGS) && tofu destroy'

.PHONY: shell
shell: ## Interactive shell in the toolbox
	$(RUN_IN_CONTAINER)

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
