### Cert Manager Archive

This directory documents a practical, certbot-driven certificate management stack for DNS-01 validation on AWS Route 53, persistent certificate storage on EBS, and distribution via S3. It contains a self-contained view of the moving parts and how they interact.

### Components
- certbot: Container recipe and Bash scripts that run renewal logic and related helpers
  - `certbot/Dockerfile`: Image based on `certbot/dns-route53` with AWS CLI and utilities
  - `certbot/renew-certificate.sh`: Executes certbot with Route 53 DNS-01 challenges, exports artefacts, and uploads to S3
  - `certbot/certificate-manager.sh`: Orchestrator that can run renewals once or on a schedule
  - `certbot/certificate-manager.service`: Systemd unit definition for running the manager as a daemon
  - `certbot/trigger-certificate-renewal.sh`: One-shot renewal trigger that mounts required paths and invokes the container
  - `certbot/setup-ebs-volume.sh`: Formats and mounts an EBS volume at `/etc/letsencrypt` (idempotent)
- GitHub Actions: Workflow to build and push the certbot image (`github-workflows/certbot-release.yml`)
- Terraform snippets (`terraform/`):
  - IAM for S3 certificate store access (read/write and read-only variants)
  - IAM for Route 53 DNS-01 challenge permissions
  - EBS volume attachment hooks and SSM document to prepare the host (`scripts.tf`)
  - CloudWatch log group configuration for certificate manager logs
  - IAM role/policy for CI to build and push the certbot image
- Scripts: Shell utilities related to container build and minimal certificate infra provisioning

### How it works
1) Persistent storage for ACME data
   - An EBS volume is mounted at `/etc/letsencrypt`. This ensures ACME account data and issued certificates survive reboots and container restarts.

2) Renewal execution
   - A lightweight container runs certbot with the `dns-route53` plugin to complete DNS-01 challenges for one or more domains.
   - The orchestrator can be executed on demand or as a daemon via systemd.

3) Artefact handling
   - Fresh certificates are written under `/etc/letsencrypt/live/<domain>/`.
   - Optional PFX bundles can be created from the PEM files when needed.
   - Certificates and related artefacts can be uploaded to an S3 bucket to serve as a central certificate store and for distribution to consumers.

4) Access control and observability
   - IAM policies grant least-privilege access for Route 53 DNS changes and S3 reads/writes to the certificate store.
   - Logs are written to a dedicated CloudWatch Logs group for troubleshooting and auditability.

### Data paths and AWS resources
- Local paths on the host
  - `/etc/letsencrypt`: EBS-backed ACME data and live certificates
  - `/var/log/letsencrypt`: Certbot logs
  - `/var/log/certificate-manager`: Manager/orchestrator logs
- AWS resources
  - Route 53 hosted zone used for DNS-01 challenges
  - S3 bucket that stores certificate artefacts (certificate store)
  - EBS volume attached to the host where certbot runs
  - CloudWatch Logs group to centralize logs

### CI integration
- The included workflow builds and pushes the certbot container image to ECR using an IAM role assumed via OIDC.
- Versioning and tagging can be derived from the commit SHA for traceability.

### Configuration highlights
- Domains and ACME account email
- Region and account for AWS operations
- S3 bucket naming and lifecycle policy for the certificate store
- EBS device name and mountpoint for `/etc/letsencrypt`
- IAM roles and policies for Route 53, S3, and CI operations

### Notes
- Scripts and Terraform files shown here illustrate the approach and its boundaries (permissions, mounts, logs, lifecycle). They are intended for reference and adaptation.

5) Apply Terraform (IAM + attachments)
   - Files in `terraform/` include:
     - `certificates.tf`: S3 cert store IAM, Route53 DNS challenge policy, EBS IAM + attachment, outputs.
     - `scripts.tf`: SSM docs to prepare directories and EBS mount.
     - `github-actions-certbot.tf`: CI role/policy for building/pushing the image.
     - `main.tf`: references ECR repo for certbot image and shared constructs.
   - Provide variables as needed (e.g., `route53_hosted_zone_id`, `bucket_suffix`, `certbot_ebs_volume_id`).

6) Run renewal
   - The daemon/systemd unit: `certbot/certificate-manager.service` launches `certificate-manager.sh` which triggers containerized renewals.
   - One-shot trigger: `certbot/trigger-certificate-renewal.sh` runs a renewal using the pushed image, mounts `/etc/letsencrypt` and uploads to S3.

Notes
- `certbot/renew-certificate.sh` uses the `certbot/dns-route53` plugin for DNS-01 challenges and uploads resulting certs to S3.
- CloudWatch log configuration for certificate manager is in `terraform/cloudwatch-agent-config.json` and `terraform/certificates.tf` (log group).
- CodeDeploy materials here are reference-only to show how deployment hooks can integrate with TLS assets if needed.


