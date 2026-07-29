# OpenTofu state + plan encryption (ADR-I005). This is the canonical pattern every later
# stack copies verbatim (only the key/method/provider local names may differ).
#
# PBKDF2 derives an AES-GCM key from a passphrase. The passphrase comes from the
# sensitive `state_passphrase` variable, supplied via TF_VAR_state_passphrase from the
# operator's break-glass-sourced shell environment — never from a tfvars file, never CI.
#
# `enforced = true` on both state and plan means OpenTofu REFUSES to read or write
# unencrypted state/plan: deleting this block (or losing the passphrase) becomes a hard
# error rather than a silent fall-back to plaintext. That is the whole point — it closes
# the "someone removed encryption and wrote plaintext state" gap.

terraform {
  encryption {
    key_provider "pbkdf2" "state" {
      passphrase = var.state_passphrase

      # Defaults made explicit for auditability. 600000 iterations + sha512 are the
      # OpenTofu defaults; keep them unless a future ADR raises the cost factor.
      key_length    = 32
      iterations    = 600000
      salt_length   = 32
      hash_function = "sha512"
    }

    method "aes_gcm" "state" {
      keys = key_provider.pbkdf2.state
    }

    state {
      method   = method.aes_gcm.state
      enforced = true
    }

    plan {
      method   = method.aes_gcm.state
      enforced = true
    }
  }
}
