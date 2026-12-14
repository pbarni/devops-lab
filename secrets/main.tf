terraform {
  required_providers {
    vault  = { source = "hashicorp/vault", version = "~> 4.4" }
    random = { source = "hashicorp/random", version = "~> 3.6" }
    local  = { source = "hashicorp/local", version = "~> 2.5" }
  }
}

provider "vault" {
  address = "http://127.0.0.1:8200"
  token   = var.vault_token
}

variable "vault_token" {
  type      = string
  sensitive = true
  default   = "dev-root-token" # Local Compose dev mode only
}

# 1. Mount a dedicated KV v2 secrets engine at "logging/"
resource "vault_mount" "logging" {
  path = "logging"
  type = "kv"
  options = {
    version = "2"
  }
}

# 2. Generate a random Grafana admin password (never written in Git)
resource "random_password" "grafana_admin" {
  length  = 20
  special = false
}

# 3. Store the password inside Vault
resource "vault_kv_secret_v2" "grafana" {
  mount = vault_mount.logging.path
  name  = "grafana"
  data_json = jsonencode({
    admin_password = random_password.grafana_admin.result
  })
}

# 4. Read-only policy for the logging stack
resource "vault_policy" "logging_reader" {
  name   = "logging-reader"
  policy = <<-EOT
    path "logging/data/grafana" {
      capabilities = ["read"]
    }
  EOT
}

# 5. AppRole login so Vault Agent can fetch secrets automatically
resource "vault_auth_backend" "approle" {
  type = "approle"
}

resource "vault_approle_auth_backend_role" "logging_stack" {
  backend        = vault_auth_backend.approle.path
  role_name      = "logging-stack"
  token_policies = [vault_policy.logging_reader.name]
  token_ttl      = 3600
}

resource "vault_approle_auth_backend_role_secret_id" "logging_stack" {
  backend   = vault_auth_backend.approle.path
  role_name = vault_approle_auth_backend_role.logging_stack.role_name
}

# 6. Write role_id & secret_id into gitignored folder for local Vault Agent
resource "local_file" "role_id" {
  content         = vault_approle_auth_backend_role.logging_stack.role_id
  filename        = "${path.module}/.generated/role_id"
  file_permission = "0600"
}

resource "local_sensitive_file" "secret_id" {
  content         = vault_approle_auth_backend_role_secret_id.logging_stack.secret_id
  filename        = "${path.module}/.generated/secret_id"
  file_permission = "0600"
}