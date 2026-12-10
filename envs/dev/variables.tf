variable "region" {
  description = "AWS region to deploy to"
  type        = string
  validation {
    condition     = contains(["us-east-1", "us-east-2", "us-west-2"], var.region)
    error_message = "region must be one of us-east-1, us-east-2 or us-west-2 (the regions with a name code in main.tf)."
  }
}

variable "allowed_ssh_cidr" {
  description = "CIDR block allowed to SSH into the VM. Set it in personal.auto.tfvars (Terraform loads *.auto.tfvars automatically) or with: export TF_VAR_allowed_ssh_cidr=\"<your IP>/32\""
  type        = string
}

variable "vm_image" {
  description = "Image to use: the owner's account ID and an AMI name pattern; the newest match is used"
  type = object({
    owner = string
    name  = string
  })
}

variable "availability_zone_id" {
  description = "Availability zone ID for the subnet (e.g. use2-az1). List them with: aws ec2 describe-availability-zones --query 'AvailabilityZones[].[ZoneId,ZoneName]' --output text"
  type        = string
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "instance_type" {
  description = "EC2 instance type"
  type        = string
  default     = "t3.micro"
}

variable "admin_ssh_public_key" {
  description = "SSH public key for the VM. Set it in personal.auto.tfvars or with: export TF_VAR_admin_ssh_public_key=\"$(cat ~/.ssh/id_ed25519.pub)\""
  type        = string
}

variable "environment" {
  description = "Environment for the deployment (dev or prod)"
  type        = string
  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be either 'dev' or 'prod'."
  }
}

variable "appname" {
  description = "Application name used in resource names"
  type        = string
}

variable "project" {
  description = "Project name, used in tags"
  type        = string
  default     = "terraform-aws-lab"
}

variable "repo" {
  description = "Repository the resources come from, used in tags"
  type        = string
  default     = "github.com/gopal-devops-labs/terraform-aws-lab"
}
