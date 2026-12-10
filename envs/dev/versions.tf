terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
  # 1.10 or later: S3 state locking without DynamoDB (use_lockfile), used from Phase 5
  required_version = ">= 1.10"
  # Phase 3 keeps the state on this machine (terraform.tfstate, git-ignored).
  # Phase 5 moves it to S3.
}
