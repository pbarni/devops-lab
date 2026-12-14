# server-logging-infra

Automated centralized logging setup built with **Packer, Ansible, Terraform, HashiCorp Vault, Docker, and Grafana/Loki/Alloy**.

Every server launched from the base image automatically ships its Docker container logs and Linux SSH auth logs (`/var/log/auth.log`) to a central logging server over a private VPC network—with no hardcoded passwords committed to Git.

## Architecture

```mermaid
flowchart LR
    subgraph AWS["AWS VPC (10.0.0.0/16)"]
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

## How It Works

* **`image/` (`Packer + Ansible`):** Builds an Ubuntu 24.04 AWS AMI with Docker, Grafana Alloy (`adm` + `docker` permissions), and hardened SSH (`PermitRootLogin no`, `PasswordAuthentication no`).
* **`infra/` (`Terraform`):** Provisions a VPC, security groups (SSH & Grafana locked to my IP; Loki restricted to internal VPC traffic), `log-server`, and a sample `web-server`.
* **`secrets/` (`Vault + Vault Agent`):** Generates a random Grafana admin password in Vault, configures AppRole auth, and injects it via file at runtime—no plaintext passwords in Git or Compose files.
* **`logging/` (`Loki + Grafana + Alloy`):** Pre-provisioned Loki datasource and a code-defined dashboard (`Web & Server Logs`) tracking request counts, 4xx/5xx error spikes, and SSH login attempts.
* **`.github/workflows/`:** Runs formatting and syntax validation on every push (`terraform`, `packer`, `ansible`, `docker compose`).

## Quick Start

### Option A: Local Prototype (Docker Compose)
```bash
docker compose up -d vault
terraform -chdir=secrets init && terraform -chdir=secrets apply -auto-approve
docker compose up -d
docker exec grafana cat /vault/secrets/grafana_password
```
Open `http://localhost:3000` (`admin` + printed password) and curl `http://localhost:8080`.

### Option B: AWS Deployment
```bash
# 1. Bake base AMI (eu-north-1)
cd image && packer init . && packer build .

# 2. Provision VPC + servers
cd ../infra && terraform init && terraform apply

# 3. Clean up when finished
terraform destroy
```
```