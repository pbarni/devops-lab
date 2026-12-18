# DevOps Lab — Centralized Server & Container Logging

Automated centralized logging stack built with **Packer, Ansible, Terraform, HashiCorp Vault, Docker, and Grafana / Loki / Alloy**.

Every server or container automatically ships its logs to a central dashboard without storing plaintext credentials in Git.

## Architecture

### Local (Docker)
```mermaid
flowchart LR
    subgraph Docker["Local Docker Network"]
        Web["web, web-2, web-3 (Nginx)"]
        Alloy["Grafana Alloy"]
        Loki["Loki (:3100)"]
        Grafana["Grafana (:3000)"]
        Vault["Vault + Vault Agent"]

        Web -->|"Docker socket"| Alloy
        Alloy -->|"Push logs"| Loki
        Loki --> Grafana
        Vault -->|"Injects admin password"| Grafana
    end
```

### Cloud (AWS)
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
            Vault -->|"Injects admin password"| Grafana
            Loki --> Grafana
        end

        Alloy -->|"Private VPC push (:3100)"| Loki
    end
```

* **Grafana Alloy:** Collects Docker container stdout/stderr logs and `/var/log/auth.log` (on EC2), forwarding them to Loki.
* **Loki:** Stores and indexes incoming log streams.
* **Grafana:** Loads a pre-configured **Server & Security Overview** dashboard as its home screen (request counts, `4xx`/`5xx` error logs, per-server traffic, SSH `sshd` events, and stack warnings).
* **Vault & Vault Agent:** Generates and injects Grafana's admin password at runtime via AppRole authentication.

## Repository Layout

```text
.
├── image/                  # Packer + Ansible: Ubuntu 24.04 AMI with Docker, Alloy, and SSH hardening
├── infra/                  # Terraform (AWS provider): VPC, security groups, log-server, web-server
├── secrets/                # Terraform (Vault provider): KV store, policies, AppRole, password generation
├── logging/                # Loki, Alloy, and Grafana provisioning configs and dashboard JSON
├── .github/workflows/      # GitHub Actions CI: formatting and syntax validation on push/PR
└── docker-compose.yml      # Local stack (Vault, Vault Agent, Loki, Grafana, Alloy, 3x Nginx)
```

---

## Scenario 1: Local Docker Environment

Runs the entire stack locally inside Docker containers. Includes a two-step test starting with 1 web container and scaling to 3 to verify Alloy's automatic container discovery.

### Prerequisites
* `docker` and `docker compose`
* `terraform` (used by `secrets/` via the HashiCorp Vault provider)

### 1. Start Vault and Generate Secrets
```bash
docker compose up -d vault
terraform -chdir=secrets init
terraform -chdir=secrets apply -auto-approve
```

### 2. Start 1 Web Container (`web`) and Verify
```bash
docker compose up -d grafana alloy web
sleep 5

# Retrieve the Vault-generated Grafana password
docker exec grafana cat /vault/secrets/grafana_password

# Generate one 200 and one 404 request on :8080
curl -s -o /dev/null http://localhost:8080
curl -s -o /dev/null http://localhost:8080/err-1
```
Open `http://localhost:3000` and log in as `admin` with the printed password. The dashboard displays **Web Requests = 2**, **HTTP Errors = 1**, and traffic for `web`.

### 3. Add 2 More Web Containers (`web-2`, `web-3`) and Verify
```bash
docker compose up -d
sleep 5

curl -s -o /dev/null http://localhost:8081
curl -s -o /dev/null http://localhost:8081/err-2
curl -s -o /dev/null http://localhost:8082
curl -s -o /dev/null http://localhost:8082/err-3
```
Grafana automatically refreshes every 5 seconds, updating totals to **Web Requests = 6**, **HTTP Errors = 3**, and displaying `web`, `web-2`, and `web-3` as separate series.

### 4. Clean Up
```bash
docker compose down -v
```

---

## Scenario 2: AWS Deployment (`eu-north-1`)

Builds a reusable Ubuntu 24.04 AMI with Packer and Ansible, then deploys a two-node setup (`log-server` and `web-server`) into a dedicated VPC with Terraform.

### Prerequisites
* `aws` CLI v2, `packer`, `terraform`, and `ansible`
* AWS credentials configured for `eu-north-1` (`aws configure`)
* SSH keypair at `~/.ssh/logging-lab`:
  ```bash
  ssh-keygen -t ed25519 -f ~/.ssh/logging-lab -N ""
  chmod 400 ~/.ssh/logging-lab
  ```

### 1. Bake the Base AMI
```bash
cd image
packer init .
packer build .
```

### 2. Provision Infrastructure
```bash
cd ../infra
terraform init
terraform apply
```
Terraform outputs `grafana_url`, `web_url`, and `get_grafana_password_cmd`. SSH (`22`) and Grafana (`3000`) are restricted to the deployer's public IP; Loki (`3100`) is open only within the VPC (`10.0.0.0/16`).

### 3. Verify
Wait ~60–75 seconds after `terraform apply` for container initialization on `log-server`, then run the command printed by `get_grafana_password_cmd` and generate sample traffic:

```bash
curl -s -o /dev/null <WEB_URL>
curl -s -o /dev/null <WEB_URL>/not-found
ssh -o PubkeyAuthentication=no -o ConnectTimeout=5 testuser@<WEB_IP> || true
```
Open `<GRAFANA_URL>` (`admin` + retrieved password) to view both the Nginx logs and the failed `sshd` attempt from `/var/log/auth.log`.

### 4. Tear Down
```bash
terraform destroy
```