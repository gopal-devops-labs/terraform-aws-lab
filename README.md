# terraform-aws-lab

An AWS infrastructure lab built the way platform and DevOps teams run
Terraform:

- **Infrastructure as code:** reusable modules, one folder per environment,
  consistent names and tags
- **Remote state:** S3 with versioning and native state locking (no DynamoDB
  table), private and HTTPS-only
- **Bootstrap scripts:** set up the state bucket and the pipeline's AWS
  identity in one command; they check everything before changing anything,
  and remove it all again on cleanup
- **Quality and security gates:** formatting, validation and TFLint on every
  commit and pull request, gitleaks for committed secrets, and Checkov for
  misconfigurations
- **Secretless CI/CD:** GitHub Actions signs in to AWS with OIDC and an IAM
  role; the scanners run without AWS access, and deploys run only by hand from
  `main` with a typed confirmation

It deploys a small, locked-down Linux VM: a VPC with a public subnet, a
security group that allows SSH only from one IP range, and an Ubuntu EC2
instance that accepts SSH keys only, requires IMDSv2 and has an encrypted disk.

This is the AWS counterpart of
[terraform-az-lab](https://github.com/gopal-devops-labs/terraform-az-lab): the
same design, layout and pipeline, rebuilt on AWS.

## About this project

A hands-on portfolio lab: I developed the Terraform code, the bootstrap scripts
and the CI/CD pipeline to build this AWS infrastructure, following enterprise
practices, and tested it end to end from a fresh clone. I played both roles:
platform engineer (the bootstrap and access) and DevOps engineer (the code and
the pipeline). Built with Claude Code as a pair programmer: I made the design
decisions, and ran, tested and reviewed every change.

Shared as is under the [MIT license](LICENSE): fork it and use it freely. It
isn't maintained for outside contributions, so issues and pull requests are
turned off.

## What it builds

```mermaid
flowchart TB
  you["You / CI runner"]
  subgraph state[" "]
    stT["<b>Resource group</b><br/>rg-tfstate-dev-use2<br/>(bootstrap script)"]:::title
    subgraph bkt[" "]
      bT["<b>S3 bucket</b><br/>tflab-tfstate-dev-use2<br/>+ 6 characters<br/>private, HTTPS only"]:::title
      obj["<b>Object</b> (the state file)<br/>dev/<br/>terraform-aws-lab.tfstate<br/>versioned,<br/>locked by .tflock"]
      bT ~~~ obj
    end
    stT ~~~ bkt
  end
  subgraph lab[" "]
    labT["<b>Resource group</b><br/>rg-tflab-dev-use2<br/>(Terraform)"]:::title
    eip["eip-tflab-dev-use2<br/>Elastic IP"]
    subgraph vpc[" "]
      vpcT["<b>VPC</b><br/>vpc-tflab-dev-use2<br/>10.10.0.0/16"]:::title
      igw["igw-tflab-dev-use2<br/>internet gateway"]
      rt["rt-vm-tflab-dev-use2<br/>route 0.0.0.0/0 to the<br/>internet gateway"]
      sg["secgrp-vm-tflab-dev-use2<br/>in: TCP 22 from<br/>allowed_ssh_cidr only<br/>out: TCP 80, 443"]
      subgraph snet[" "]
        snetT["<b>Subnet</b><br/>snet-vm-tflab-dev-use2<br/>10.10.1.0/24, use2-az1"]:::title
        nic["nic-tflab-dev-use2"]
        vm["vm-tflab-dev-use2-01<br/>Ubuntu 24.04, t3.micro<br/>IMDSv2, encrypted disk"]
        snetT ~~~ nic
        nic --> vm
      end
      vpcT ~~~ igw
      vpcT ~~~ sg
      igw ~~~ rt
      rt -. "used by" .-> snet
      sg -. "attached to" .-> nic
    end
    labT ~~~ eip
    labT ~~~ vpc
    eip --> nic
  end
  you -- "state, IAM sign-in" --> obj
  you -- "SSH (key only)" --> eip
  classDef title fill:none,stroke:none
  %% Line styles: thicker, colored. Links are numbered in the order they appear above
  %% (the invisible ~~~ links count too, so they're skipped here).
  linkStyle 3,7,8,11 stroke:#2f81f7,stroke-width:3.0px
  linkStyle 12,13 stroke:#f0883e,stroke-width:3.0px
  style state stroke:#3fb950,stroke-width:3.0px
  style lab stroke:#3fb950,stroke-width:3.0px
  style bkt stroke:#d29922,stroke-width:3.0px
  style vpc stroke:#a371f7,stroke-width:3.0px
  style snet stroke:#a371f7,stroke-width:3.0px
```

| Module | Resources |
|---|---|
| `modules/network` | VPC, subnet (`cidrsubnet` of the VPC range, pinned to an availability zone ID), internet gateway, route table, security group (SSH in from one range, HTTP/HTTPS out), and the VPC's default security group emptied |
| `modules/linux_vm` | Newest Ubuntu 24.04 image from Canonical, key pair, network interface, EC2 instance (IMDSv2 required, encrypted gp3 disk), Elastic IP |
| `envs/dev` | Provider with default tags, a tag-based resource group, naming (`locals`), calls both modules |
| `bootstrap/` | One-time scripts, run before Terraform: the state bucket, and the pipeline's OIDC provider, IAM role and GitHub secrets. `bootstrap.sh` runs both in the right order (setup or cleanup). |

AWS resource groups are saved tag queries: they list the lab's resources in the
console but don't own them, so cleanup is `terraform destroy`.

## Repository layout

```
.
├── .github/
│   ├── workflows/
│   │   ├── terraform-ci.yml      # every PR: checks job, then plan job
│   │   └── terraform-deploy.yml  # by hand from main: plan | apply | destroy
│   └── CODEOWNERS
├── bootstrap/
│   ├── bootstrap.sh              # runs both scripts below in order: setup | cleanup
│   ├── state-storage.sh          # state bucket (versioned, private, HTTPS only), backend.hcl
│   └── pipeline-identity.sh      # OIDC provider, IAM role, GitHub secrets
├── envs/
│   └── dev/                      # root configuration for dev
│       ├── main.tf               # provider, resource group, locals (names, tags), module calls
│       ├── variables.tf
│       ├── outputs.tf
│       ├── versions.tf           # provider pins + empty s3 backend block
│       ├── terraform.tfvars      # non-secret dev values
│       └── backend.hcl.example   # template for backend.hcl (git-ignored)
├── modules/
│   ├── network/
│   └── linux_vm/
├── .pre-commit-config.yaml       # fmt, validate, TFLint, gitleaks
├── .tflint.hcl                   # TFLint core + AWS rulesets
├── .gitignore                    # state, plans, personal values, keys, secrets
└── LICENSE                       # MIT
```

## Design choices

**Infrastructure**
- **Naming:** `<type>-<app>-<environment>-<region code>`, built in one `locals`
  block (`vm-tflab-dev-use2-01`); an unsupported region fails at `plan`.
- **Tags on every resource:** `environment`, `project`, `managed_by`, `repo`,
  set once in the provider's `default_tags`.
- **Remote state in S3:** versioned, encrypted, private (Block Public Access)
  and HTTPS-only; Terraform's native lock file (`use_lockfile`) replaces the
  DynamoDB lock table.
- **Bootstrap scripts outside Terraform:** the state bucket has to exist before
  Terraform can use it.
- **Modules don't configure providers:** the provider and backend live only in
  `envs/dev`, so the modules work the same in any environment.
- **No personal values in the repo:** the SSH key and the allowed source range
  are inputs, and validation rejects `0.0.0.0/0`.
- **Hardened VM:** IMDSv2 required, encrypted root disk, outbound limited to
  HTTP and HTTPS, and the VPC's default security group left empty.
- **Availability zone pinned by ID** (`use2-az1`), not by name: zone names map
  to different physical zones in each account.

**Pipeline**
- **OIDC, no access keys:** nothing to store or rotate; the IAM role trusts
  only PRs in this repo and runs from `main`, identified by the repo's numeric
  ID.
- **Scanners never get AWS access:** the `checks` job runs without AWS
  credentials; only the separate `plan` job can sign in.
- **Actions pinned to commit SHAs:** a moved tag can't change the code that
  runs.
- **Deploys only by hand from `main`:** with a typed confirmation, applying
  exactly the saved plan.
- **Account ID masked in the logs:** ARNs in plans contain it, so the AWS
  sign-in step registers it as a secret; the role ARN and bucket name are
  GitHub secrets.

**Lab shortcuts** (an enterprise setup would not allow these):
- The pipeline role has PowerUserAccess on the whole account, not a policy
  limited to EC2, VPC and its state prefix.
- One role runs both PR plans and deploys; production gives plans a read-only
  role.
- The VM has a public IP, with SSH open to one IP range; production would use
  a private subnet with SSM Session Manager and no inbound port.
- Everything runs in one account; production separates accounts per
  environment under AWS Organizations, with Control Tower and SCPs as
  guardrails.
- One person holds both roles here (see [About](#about-this-project)). In
  enterprise environments, different teams hold them, with different access:
  - **Platform team (elevated access)** runs the bootstrap: IAM rights to
    create the OIDC identity provider and roles (`iam:CreateOpenIDConnectProvider`,
    `iam:CreateRole`, `iam:AttachRolePolicy`), S3 rights to create the state
    bucket, and **admin** on the repo to set the pipeline's secrets.
  - **DevOps team (restricted access)** changes the code and runs the
    pipeline: **write** access to the repo. AWS changes go through the
    pipeline's role, not their own accounts. To run `terraform plan` locally,
    they also need read and write on the state prefix in the bucket and
    read-only access to the lab resources.

## Prerequisites

- macOS or Linux (on Windows, WSL) with the AWS CLI 2.32 or later, Terraform
  1.10 or later, and the GitHub CLI (`gh auth login`)
- An SSH key pair: `ssh-keygen -t ed25519`
- Your own AWS account and an IAM user with **AdministratorAccess** and
  **SignInLocalDevelopmentAccess**, signed in with short-lived credentials:
  `aws login --profile tflab` and `export AWS_PROFILE=tflab` (no access keys)
- Your own copy of this repo (a fork) where you're **admin**, so the bootstrap
  can set the pipeline's secrets. Forks start with Actions turned off: turn
  them on in the fork's Actions tab. In your copy, update `repo` in
  `envs/dev/terraform.tfvars` (a tag on every resource) and the owner in
  `.github/CODEOWNERS`. If the bootstrap picks the original repo instead of
  yours, set `GH_REPO=your-name/terraform-aws-lab` and rerun.
- Optional, for the quality and security checks: pre-commit, TFLint and
  Checkov

## Quick start

```bash
# 1. One-time bootstrap (safe to run again): the state bucket, envs/dev/backend.hcl,
#    and the pipeline's OIDC provider, IAM role and GitHub secrets. Checks everything
#    first, then asks once.
export AWS_PROFILE=tflab
./bootstrap/bootstrap.sh setup us-east-2
#    Without the pipeline: ./bootstrap/state-storage.sh setup us-east-2 dev

# 2. Your personal values (git-ignored)
cd envs/dev
cat > personal.auto.tfvars <<EOF
allowed_ssh_cidr     = "$(curl -s https://api.ipify.org)/32"
admin_ssh_public_key = "$(cat ~/.ssh/id_ed25519.pub)"
EOF

# 3. Initialize with the remote backend (envs/dev/backend.hcl comes from step 1),
#    then plan and apply
terraform init -backend-config=backend.hcl
terraform plan -input=false -out=tfplan
terraform apply tfplan

# 4. Connect
$(terraform output -raw ssh_command)
```

In the AWS console, select the region **US East (Ohio) us-east-2** at the top
right: most services show only the selected region.

On a second machine, `envs/dev/backend.hcl` (git-ignored) is missing. Recreate
it with `./bootstrap/state-storage.sh setup us-east-2 dev`, which reuses the
existing bucket, then run step 3.

When you're done, follow [Cleanup](#cleanup) to remove the lab, so it doesn't
keep costing money.

## Quality and security checks

- **Code quality:** `terraform fmt`, `terraform validate` and TFLint, on every
  commit (pre-commit) and every PR (CI)
- **Security:** gitleaks for committed secrets on every commit; Checkov for
  misconfigurations before a PR and on every PR
- **Change review:** every PR runs `terraform plan`, so reviewers see exactly
  what would change

```bash
pre-commit install                            # once: fmt, validate, TFLint and gitleaks on every commit
pre-commit run --all-files                    # all of them, on the whole repo
checkov -d . --framework terraform --quiet    # before opening a PR
```

## CI/CD

```mermaid
flowchart LR
  pr["Pull request to main"] --> checks["checks job<br/>fmt, validate, TFLint, Checkov<br/>(no AWS access)"]
  checks -- pass --> plan["plan job<br/>OIDC sign-in, terraform plan,<br/>change list on the run summary"]
  plan --> merge["Review and merge"]
  merge --> deploy["terraform-deploy (by hand, main only)<br/>plan | apply | destroy"]
```

| Workflow | Runs when | What it does |
|---|---|---|
| `terraform-ci` | Every PR to `main` that changes `envs/`, `modules/`, `.tflint.hcl` or the workflows | `checks` job, then the `plan` job against the shared dev state. The run's summary lists each change (action and address only). PRs from forks get the checks but no plan. |
| `terraform-deploy` | Started by hand from `main` (Actions → terraform-deploy → Run workflow) | `plan`, `apply` or `destroy` for dev. `apply` and `destroy` run only if the `confirm` box repeats the action name. It applies the saved plan file, so it does exactly what the log shows. One run at a time; others queue. |

```bash
gh workflow run terraform-deploy.yml -f action=plan
gh workflow run terraform-deploy.yml -f action=apply -f confirm=apply
gh workflow run terraform-deploy.yml -f action=destroy -f confirm=destroy
gh run watch
```

## Cleanup

The lab runs in your own AWS account, and you pay for what it creates.

When you're done, remove everything in this order:

```bash
# 1. The lab resources
cd envs/dev
terraform destroy

# 2. The bootstrap: the state bucket, the pipeline's role and the GitHub secrets
cd ../..
./bootstrap/bootstrap.sh cleanup us-east-2
```
