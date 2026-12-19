# DevOps Lab — Centralized Server & Container Logging

Automated centralized logging stack built with **Packer, Ansible, Terraform, HashiCorp Vault, Docker, and Grafana / Loki / Alloy**.

Servers and containers automatically ship logs to a central dashboard without storing plaintext credentials in Git.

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
        subgraph Web["web-server (t3.micro, 1..N)"]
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
* **Grafana:** Loads a pre-configured **Server & Security Overview** dashboard as the home screen (request counts, `4xx`/`5xx` error logs, per-server traffic, SSH `sshd` events, and stack warnings).
* **Vault & Vault Agent:** Generates and injects Grafana's admin password at runtime via AppRole authentication.

## Repository Layout

```text
.
├── image/                  # Packer + Ansible: Ubuntu 24.04 AMI with Docker, Alloy, and SSH hardening
├── infra/                  # Terraform (AWS provider): VPC, security groups, log-server, web-server(s)
├── secrets/                # Terraform (Vault provider): KV store, policies, AppRole, password generation
├── logging/                # Loki, Alloy, and Grafana provisioning configs and dashboard JSON
├── .github/workflows/      # GitHub Actions CI: formatting and syntax validation on push/PR
└── docker-compose.yml      # Local stack (Vault, Vault Agent, Loki, Grafana, Alloy, 3x Nginx)
```

---

## Scenario 1: Local Docker Demo

Runs the full stack locally inside Docker containers. Starts with a single web container and scales to three to demonstrate Alloy's automatic container discovery.

### Prerequisites
* `docker` and `docker compose`
* `terraform` (used by `secrets/` via the HashiCorp Vault provider)

### 0. Fresh Clone (Optional)
```bash
mkdir -p ~/projects/tmp && cd ~/projects/tmp
git clone https://github.com/pbarni/devops-lab.git
cd devops-lab
```

### 1. Start Vault and Generate Secrets
Removes any prior volumes and local state before starting so Grafana loads the newly generated password on boot.
```bash
docker compose down -v
rm -rf secrets/.generated secrets/terraform.tfstate*

docker compose up -d vault
sleep 2
terraform -chdir=secrets init
terraform -chdir=secrets apply -auto-approve
```

### 2. Start 1 Web Container (`web`) and Verify
Passing explicit service names starts only those services and their dependencies, leaving `web-2` and `web-3` stopped.
```bash
docker compose up -d grafana alloy web
sleep 5

# Print the Vault-generated Grafana admin password
echo "Password: $(docker exec grafana cat /vault/secrets/grafana_password)"

# Generate one 200 and one 404 request on :8080
curl -s -o /dev/null http://localhost:8080
curl -s -o /dev/null http://localhost:8080/err-1
```
Open **`http://localhost:3000`** and authenticate with:
* **Username:** `admin`
* **Password:** value printed above (skip the password-change prompt if shown)

Expected dashboard state: **Web Requests = 2**, **HTTP Errors = 1**, traffic series for `web`.

### 3. Scale to 3 Web Containers (`web-2`, `web-3`)
Running `docker compose up -d` with no service arguments starts the remaining services defined in `docker-compose.yml`.
```bash
docker compose up -d
sleep 5

curl -s -o /dev/null http://localhost:8081
curl -s -o /dev/null http://localhost:8081/err-2
curl -s -o /dev/null http://localhost:8082
curl -s -o /dev/null http://localhost:8082/err-3
```
Grafana auto-refreshes every 5 seconds. Expected dashboard state: **Web Requests = 6**, **HTTP Errors = 3**, with `web`, `web-2`, and `web-3` as separate series.

### 4. Clean Up
```bash
docker compose down -v
```

---

## Scenario 2: AWS Demo (`eu-north-1`)

Builds a reusable Ubuntu 24.04 AMI with Packer and Ansible, then provisions `log-server` and 1–3 `web-server` EC2 instances in a dedicated VPC with Terraform.

### Prerequisites
* `aws` CLI v2, `packer`, `terraform`, and `ansible`
* AWS credentials configured for `eu-north-1`:
  ```bash
  aws sts get-caller-identity
  ```
* SSH keypair at `~/.ssh/logging-lab`:
  ```bash
  ssh-keygen -t ed25519 -f ~/.ssh/logging-lab -N ""
  chmod 400 ~/.ssh/logging-lab
  ```

### 1. Bake the Base AMI (Initial Run / `image/` Changes Only)
Build time is ~12 minutes. Terraform selects the newest `logging-base-*` AMI automatically, so subsequent runs can proceed directly to step 2.
```bash
cd image
packer init .
packer build .
```

### 2. Provision Infrastructure (1 Web Server)
```bash
cd ../infra
terraform init
terraform apply
```
Terraform outputs:
* `grafana_url` — `http://<LOG_SERVER_IP>:3000`
* `web_urls` — list of web server HTTP URLs
* `web_ips` — list of web server public IPs
* `get_grafana_password_cmd` — SSH command to retrieve the Vault-generated admin password

SSH (`22`) and Grafana (`3000`) are restricted to the deployer's public IP; Loki (`3100`) is accessible only within the VPC (`10.0.0.0/16`).

### 3. Verify (1 Web Server)
Wait ~60–75 seconds after `terraform apply` for `log-server` container initialization, then execute:
```bash
# Print the Vault-generated Grafana password (use the exact command from Terraform output)
echo "Password: $(ssh -i ~/.ssh/logging-lab -o StrictHostKeyChecking=no ubuntu@<LOG_SERVER_IP> "docker exec grafana cat /vault/secrets/grafana_password")"

# Generate one 200, one 404, and one failed SSH login
curl -s -o /dev/null http://<WEB_IP>
curl -s -o /dev/null http://<WEB_IP>/not-found
ssh -o StrictHostKeyChecking=no -o PubkeyAuthentication=no -o ConnectTimeout=5 testuser@<WEB_IP> || true
```
Open **`<GRAFANA_URL>`** (`admin` + printed password). Expected dashboard state: **Web Requests = 2**, **HTTP Errors = 1**, **Failed SSH Logins = 1**, alongside the Nginx and `sshd` log streams.

*(Note: Packer's build SSH session remains recorded in `/var/log/auth.log` from the baked AMI.)*

### 4. Scale to 3 Web Servers (`web-server`, `web-server-2`, `web-server-3`)
`infra/compute.tf` exposes `variable "web_count"` (default `1`). Increasing it preserves `log-server` and `web-server` and adds two additional nodes:
```bash
terraform apply -var="web_count=3"
```
Wait ~45 seconds for the new instances to boot, then generate traffic across all three nodes (no `jq` dependency):
```bash
for IP in $(terraform output web_ips | grep -oE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+'); do
  echo "Testing $IP ..."
  curl -s -o /dev/null "http://$IP"
  curl -s -o /dev/null "http://$IP/not-found"
  ssh -o StrictHostKeyChecking=no -o PubkeyAuthentication=no -o ConnectTimeout=5 "testuser@$IP" || true
done
```
Grafana auto-refreshes every 5 seconds and displays `web`, `web-2`, and `web-3` as separate series (`ip-10-0-1-20`, `ip-10-0-1-21`, `ip-10-0-1-22`). When executed after step 3, totals update to **Web Requests = 8**, **HTTP Errors = 4**, **Failed SSH Logins = 4**.

### 5. Tear Down
Execute `terraform destroy` inside `infra/` before deleting any temporary clone directory:
```bash
terraform destroy -var="web_count=3"
```
When running from a temporary clone:
```bash
terraform destroy -var="web_count=3" -auto-approve && cd ~ && rm -rf ~/projects/tmp/devops-lab
```

### 6. Optional: Clean Up Old Packer AMIs & Snapshots
`terraform destroy` removes EC2 instances and VPC resources, not Packer AMIs. To deregister older `logging-base-*` AMIs while retaining the newest image:
```bash
REGION="eu-north-1"
KEEP_AMI="<NEWEST_AMI_ID>"

for AMI in $(aws ec2 describe-images --region "$REGION" --owners self \
  --filters "Name=name,Values=logging-base-*" \
  --query "Images[?ImageId!='${KEEP_AMI}'].ImageId" --output text); do
  echo "Deregistering old AMI: $AMI"
  SNAPS=$(aws ec2 describe-images --region "$REGION" --image-ids "$AMI" \
    --query "Images[0].BlockDeviceMappings[*].Ebs.SnapshotId" --output text)
  aws ec2 deregister-image --region "$REGION" --image-id "$AMI"
  for SNAP in $SNAPS; do
    echo "Deleting snapshot: $SNAP"
    aws ec2 delete-snapshot --region "$REGION" --snapshot-id "$SNAP"
  done
done
```

---

## Troubleshooting

### Local: Grafana login error on re-run
Grafana reads `GF_SECURITY_ADMIN_PASSWORD__FILE` only on initial database creation inside the `grafana-data` volume. Either wipe volumes prior to starting (`docker compose down -v`), or reset the password to match the current Vault secret:
```bash
docker exec grafana grafana cli admin reset-admin-password "$(docker exec grafana cat /vault/secrets/grafana_password)"
```

### WSL 2 / Docker Desktop: `ports are not available` on `8080`
Windows WinNAT / Hyper-V can dynamically reserve a 100-port block overlapping `8080–8082`. Inspect excluded ranges in PowerShell:
```powershell
netsh interface ipv4 show excludedportrange protocol=tcp
```
If a range covers `8080`, restart WinNAT from an elevated PowerShell prompt:
```powershell
net stop winnat
net start winnat
```
If WSL 2 loses outbound connectivity after restarting `winnat`, resync the Host Network Service and restart WSL:
```powershell
Restart-Service hns
wsl --shutdown
```

### AWS: `No such container: grafana` when fetching password
`log-server` cloud-init initialization takes ~60–75 seconds after `terraform apply`. Wait 20–30 seconds and retry.

### General: `terraform -chdir=~/...` fails
Bash does not expand `~` after `-chdir=`. Change into the target directory first (`cd infra && terraform ...`) or use an explicit path (`$HOME/...`).