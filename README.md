# DevOps Lab — Centralized Server & Container Logging

Automated centralized logging stack built with **Packer, Ansible, Terraform, HashiCorp Vault, Docker, and Grafana / Loki / Alloy**.

Servers launched from the base image automatically ship their container logs and Linux SSH authentication logs (`/var/log/auth.log`) to a central logging server over a private VPC network—with no plaintext passwords committed to Git.

## Architecture

```mermaid
flowchart LR
    subgraph AWS["AWS VPC — eu-north-1 (10.0.0.0/16)"]
        subgraph Web["web-server (t3.micro)"]
            Nginx["Nginx Container"]
            Auth["/var/log/auth.log"]
            Alloy["Grafana Alloy"]
            Nginx --> Alloy
            Auth --> Alloy
        end

        subgraph Log["log-server (t3.small)"]
            Loki["Loki (:3100)"]
            Grafana["Grafana (:3000)"]
            Vault["Vault + Vault Agent"]
            Vault -->|injects admin password| Grafana
            Loki --> Grafana
        end

        Alloy -->|"Private VPC push (:3100)"| Loki
    end
```

## Repo Structure

```text
.
├── image/                  # Packer + Ansible: bakes Ubuntu 24.04 AMI (Docker, Alloy, SSH hardening)
├── infra/                  # Terraform: VPC, security groups, log-server & web-server EC2s
├── secrets/                # Vault Terraform config + Vault Agent template (AppRole auth)
├── logging/                # Loki config, Alloy config, Grafana provisioning & dashboard JSON
├── .github/workflows/      # GitHub Actions CI: formats & validates all configs on push
└── docker-compose.yml      # Local multi-container test environment (Vault, Loki, Grafana, Alloy, 3x Nginx)
```

## What It Shows in Grafana

Grafana opens directly onto the **Server & Security Overview** dashboard, filtered for signal over noise:
* **KPI Cards:** Total Web Requests (15m), HTTP 4xx/5xx Errors, and Failed SSH Logins
* **Web Errors Only:** Shows `4xx`/`5xx` requests tagged by container (`web`, `web-2`, `web-3`) without `200 OK` clutter
* **Requests per Minute (by Server):** Live traffic split per Nginx container
* **SSH Login Activity:** Filtered strictly to `sshd` events from `/var/log/auth.log` (AWS)
* **Infra Errors Only:** Catches `error`/`warn` events across Vault, Loki, and Alloy

---

## Quick Start

### Option A: Local Test Stack (Docker Compose)
Spins up Vault, Vault Agent, Loki, Grafana, Alloy, and 3 Nginx containers (`:8080`, `:8081`, `:8082`):

```bash
# 1. Start Vault first
docker compose up -d vault

# 2. Let Terraform configure Vault AppRole & generate a random Grafana password
terraform -chdir=secrets init && terraform -chdir=secrets apply -auto-approve

# 3. Boot the rest of the stack
docker compose up -d

# 4. Print the generated Grafana password & generate sample traffic
docker exec grafana cat /vault/secrets/grafana_password
curl -s -o /dev/null http://localhost:8080
curl -s -o /dev/null http://localhost:8081/test-404
curl -s -o /dev/null http://localhost:8082/test-404
```

Open `http://localhost:3000` (`admin` + printed password). Clean up with `docker compose down -v`.

---

### Option B: AWS Deployment (`eu-north-1`)

#### Prerequisites
* `aws` CLI v2, `packer`, `terraform`, and `ansible` installed
* AWS credentials configured (`aws configure` with region `eu-north-1`)
* SSH key created at `~/.ssh/logging-lab`:
  ```bash
  ssh-keygen -t ed25519 -f ~/.ssh/logging-lab -N ""
  ```

#### Deploy
```bash
# 1. Bake the base Ubuntu AMI (Docker + Alloy + SSH hardening)
cd image && packer init . && packer build .

# 2. Provision VPC, security groups (SSH & Grafana locked to your IP), and EC2s
cd ../infra && terraform init && terraform apply

# 3. Tear down everything when finished
terraform destroy
```