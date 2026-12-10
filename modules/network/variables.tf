variable "vpc_name" {
  description = "Name of the VPC"
  type        = string
}
variable "subnet_name" {
  description = "Name of the subnet"
  type        = string
}
variable "internet_gateway_name" {
  description = "Name of the internet gateway"
  type        = string
}
variable "route_table_name" {
  description = "Name of the subnet's route table"
  type        = string
}
variable "security_group_name" {
  description = "Name of the VM's security group"
  type        = string
}
variable "availability_zone_id" {
  description = "Availability zone ID for the subnet, e.g. use2-az1. Zone names (us-east-2a) map to different physical zones in each account; zone IDs are the same everywhere."
  type        = string
}
variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string
  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0))
    error_message = "vpc_cidr must be a valid CIDR block, for example 10.10.0.0/16."
  }
}
variable "allowed_ssh_cidr" {
  description = "CIDR block allowed to SSH into the VM. Set it in personal.auto.tfvars or with: export TF_VAR_allowed_ssh_cidr=<your IP>/32"
  type        = string
  validation {
    condition     = can(cidrhost(var.allowed_ssh_cidr, 0)) && var.allowed_ssh_cidr != "0.0.0.0/0"
    error_message = "allowed_ssh_cidr must be a valid CIDR and cannot be 0.0.0.0/0."
  }
}
