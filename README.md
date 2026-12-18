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
* **Grafana:** Loads a pre-configured **Server & Security Overview** dashboard as its home screen (request counts, `4xx`/`5xx` error logs, per-server traffic, SSH `sshd` events, and stack warnings).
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

Runs the entire stack locally inside Docker containers. Starts with 1 web container and scales to 3 to verify Alloy's automatic container discovery.

### Prerequisites
* `docker` and `docker compose`
* `terraform` (used by `secrets/` via the HashiCorp Vault provider)

### 0. Fresh Clone (Optional)
If you want a clean sandbox run:
```bash
mkdir -p ~/projects/tmp && cd ~/projects/tmp
git clone https://github.com/pbarni/devops-lab.git
cd devops-lab
```

### 1. Start Vault and Generate Secrets
If re-running from an earlier session, wipe old volumes/state first so Grafana picks up the newly generated password:
```bash
docker compose down -v
rm -rf secrets/.generated secrets/terraform.tfstate*

docker compose up -d vault
sleep 2
terraform -chdir=secrets init
terraform -chdir=secrets apply -auto-approve
```

### 2. Start 1 Web Container (`web`) and Verify
Passing explicit service names starts only those services (and their dependencies), leaving `web-2` and `web-3` stopped:
```bash
docker compose up -d grafana alloy web
sleep 5

# Print the Vault-generated Grafana admin password
echo "Password: $(docker exec grafana cat /vault/secrets/grafana_password)"

# Generate one 200 and one 404 request on :8080
curl -s -o /dev/null http://localhost:8080
curl -s -o /dev/null http://localhost:8080/err-1
```
Open **`http://localhost:3000`** and log in with:
* **Username:** `admin`
* **Password:** the string printed above (click **Skip** if prompted to change it)

The dashboard displays **Web Requests = 2**, **HTTP Errors = 1**, and traffic for `web`.

### 3. Scale to 3 Web Containers (`web-2`, `web-3`)
Running `docker compose up -d` with no service names starts the remaining containers in `docker-compose.yml`:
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

## Scenario 2: AWS Demo (`eu-north-1`)

Builds a reusable Ubuntu 24.04 AMI with Packer and Ansible, then deploys `log-server` and 1–3 `web-server` EC2 instances into a dedicated VPC with Terraform.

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

### 1. Bake the Base AMI (Only Once / When `image/` Changes)
You only need to run this once (takes ~12 minutes). Terraform automatically selects the newest `logging-base-*` AMI, so repeat demos can skip straight to step 2.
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

SSH (`22`) and Grafana (`3000`) are restricted to your current public IP; Loki (`3100`) is open only within the VPC (`10.0.0.0/16`).

### 3. Verify (1 Web Server)
Wait **~60–75 seconds** after `terraform apply` for `log-server` to finish initializing its containers, then run:
```bash
# Print the Vault-generated Grafana password (use the exact command from Terraform output)
ssh -i ~/.ssh/logging-lab -o StrictHostKeyChecking=no ubuntu@<LOG_SERVER_IP> "docker exec grafana cat /vault/secrets/grafana_password"

# Generate one 200, one 404, and one failed SSH login
curl -s -o /dev/null http://<WEB_IP>
curl -s -o /dev/null http://<WEB_IP>/not-found
ssh -o StrictHostKeyChecking=no -o PubkeyAuthentication=no -o ConnectTimeout=5 testuser@<WEB_IP> || true
```
Open **`<GRAFANA_URL>`** (`admin` + printed password). The dashboard shows **Web Requests = 2**, **HTTP Errors = 1**, **Failed SSH Logins = 1**, plus the Nginx and `sshd` log streams.

*(Note: Packer's own build SSH session appears in `/var/log/auth.log` from the baked AMI.)*

### 4. Scale to 3 Web Servers (`web-server`, `web-server-2`, `web-server-3`)
`infra/compute.tf` includes `variable "web_count"` (default `1`). Increasing it leaves `log-server` and `web-server` untouched and adds two more nodes:
```bash
terraform apply -var="web_count=3"
```
Wait **~45 seconds** for the two new instances to boot, then generate traffic on all 3 servers (no `jq` required):
```bash
for IP in $(terraform output web_ips | grep -oE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+'); do
  echo "Testing $IP ..."
  curl -s -o /dev/null "http://$IP"
  curl -s -o /dev/null "http://$IP/not-found"
  ssh -o StrictHostKeyChecking=no -o PubkeyAuthentication=no -o ConnectTimeout=5 "testuser@$IP" || true
done
```
Grafana refreshes every 5 seconds and displays `web`, `web-2`, and `web-3` as separate series (`ip-10-0-1-20`, `ip-10-0-1-21`, `ip-10-0-1-22`). If you already ran step 3, totals jump to **Web Requests = 8**, **HTTP Errors = 4**, **Failed SSH Logins = 4**.

### 5. Tear Down
Always run `terraform destroy` inside `infra/` **before** deleting any temporary clone directory (and chain with `&&` so the folder is kept if destroy fails):
```bash
terraform destroy -var="web_count=3"
```
If you ran in a temp clone:
```bash
terraform destroy -var="web_count=3" -auto-approve && cd ~ && rm -rf ~/projects/tmp/devops-lab
```

### 6. Optional: Clean Up Old Packer AMIs & Snapshots
`terraform destroy` removes EC2 instances and the VPC, **not** Packer AMIs. To deregister older `logging-base-*` AMIs (keeping the newest one):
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
Grafana only reads `GF_SECURITY_ADMIN_PASSWORD__FILE` on its **first** boot when creating its SQLite database inside the `grafana-data` volume. Either wipe volumes before starting fresh (`docker compose down -v`), or force-sync the password:
```bash
docker exec grafana grafana cli admin reset-admin-password "$(docker exec grafana cat /vault/secrets/grafana_password)"
```

### WSL 2 / Docker Desktop: `ports are not available` on `8080`
Windows WinNAT / Hyper-V can dynamically reserve a 100-port block covering `8080–8082`. Check in PowerShell:
```powershell
netsh interface ipv4 show excludedportrange protocol=tcp
```
If a range covers `8080`, reset WinNAT (run PowerShell **as Administrator**):
```powershell
net stop winnat
net start winnat
```
If WSL 2 loses outbound internet after restarting `winnat`, resync the Host Network Service and restart WSL:
```powershell
Restart-Service hns
wsl --shutdown
```

### AWS: `No such container: grafana` when fetching password
`log-server` is still finishing its cloud-init boot (~60–75 seconds after `terraform apply`). Wait 20–30 seconds and run the command again.

### General: `terraform -chdir=~/...` fails
Bash does not expand `~` after `-chdir=`. Either `cd` into the directory first (`cd infra && terraform ...`) or pass an explicit path like `$HOME/projects/tmp/devops-lab/infra`.