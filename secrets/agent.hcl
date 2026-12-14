vault {
  address = "http://vault:8200"
}

auto_auth {
  method "approle" {
    mount_path = "auth/approle"
    config = {
      role_id_file_path                   = "/vault/auth/role_id"
      secret_id_file_path                 = "/vault/auth/secret_id"
      remove_secret_id_file_after_reading = false
    }
  }
}

template {
  contents    = "{{- with secret \"logging/data/grafana\" -}}{{ .Data.data.admin_password }}{{- end -}}"
  destination = "/vault/secrets/grafana_password"
  perms       = "0644"
}
