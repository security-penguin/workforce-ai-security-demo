# State backend.
#
# DEFAULT: local state (a `terraform.tfstate` file next to this config, gitignored). That is fine for
# a single operator running one demo VM, and it is the zero-setup path.
#
# NOTE: state is ALWAYS encrypted at rest by encryption.tf (it refuses to write plaintext), so local
# state is not plaintext - but it lives only on your machine. If you want shared/remote state, put an
# S3-compatible backend here instead and pass its config at init:
#
#   terraform {
#     backend "s3" {}
#   }
#   # tofu init -backend-config=backend.s3.hcl -backend-config="key=stacks/workforce-demo.tfstate"
#
# with AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY in the environment (see secrets.op.env.example).
