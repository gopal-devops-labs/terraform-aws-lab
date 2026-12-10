terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
  # 1.10 or later: S3 state locking without DynamoDB (use_lockfile), used from Phase 5
  required_version = ">= 1.10"
  # The state lives in S3. The values are left out on purpose ("partial configuration")
  # and come from envs/dev/backend.hcl, which is git-ignored:
  #   terraform init -backend-config=backend.hcl
  # On a fresh clone that file is missing. Create it first (see backend.hcl.example or the
  # README, Quick start); don't answer init's prompts, because they don't ask for everything.
  backend "s3" {}
}
