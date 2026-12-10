provider "aws" {
  region = var.region
  # Tags on every resource this configuration creates. Azure needs a tags
  # argument on each resource; the AWS provider can set them in one place.
  default_tags {
    tags = local.tags
  }
}

# The counterpart of the Azure resource group, with one big difference: an AWS
# resource group is only a saved tag query. It lists the lab's resources in the
# console (Resource Groups & Tag Editor) but doesn't own them; deleting it
# deletes nothing else. Cleanup is terraform destroy.
resource "aws_resourcegroups_group" "main" {
  name        = local.resource_group_name
  description = "Resources of ${var.project} in ${var.environment}" # letters, digits, spaces, _ . - only
  tags        = { Name = local.resource_group_name }

  resource_query {
    query = jsonencode({
      ResourceTypeFilters = ["AWS::AllSupported"]
      TagFilters = [
        { Key = "project", Values = [var.project] },
        { Key = "environment", Values = [var.environment] },
        { Key = "managed_by", Values = ["terraform"] }, # not the state bucket (managed_by = bootstrap-script)
      ]
    })
  }
}

module "network" {
  source                = "../../modules/network"
  vpc_name              = local.vpc_name
  subnet_name           = local.subnet_name
  internet_gateway_name = local.internet_gateway_name
  route_table_name      = local.route_table_name
  security_group_name   = local.security_group_name
  vpc_cidr              = var.vpc_cidr
  availability_zone_id  = var.availability_zone_id
  allowed_ssh_cidr      = var.allowed_ssh_cidr # from personal.auto.tfvars
}

module "linux_vm" {
  source               = "../../modules/linux_vm"
  instance_type        = var.instance_type
  vm_name              = local.vm_name
  vm_image             = var.vm_image
  nic_name             = local.nic_name
  pip_name             = local.pip_name
  key_pair_name        = local.key_pair_name
  admin_ssh_public_key = var.admin_ssh_public_key # from personal.auto.tfvars
  subnet_id            = module.network.subnet_id
  security_group_id    = module.network.security_group_id
}

locals {
  name_suffix           = "${var.appname}-${var.environment}-${local.region}"
  resource_group_name   = "rg-${local.name_suffix}"
  vpc_name              = "vpc-${local.name_suffix}"
  subnet_name           = "snet-vm-${local.name_suffix}"
  internet_gateway_name = "igw-${local.name_suffix}"
  route_table_name      = "rt-vm-${local.name_suffix}"
  security_group_name   = "secgrp-vm-${local.name_suffix}" # AWS reserves "sg-" for security group IDs
  nic_name              = "nic-${local.name_suffix}"
  pip_name              = "eip-${local.name_suffix}"
  key_pair_name         = "kp-${local.name_suffix}"
  vm_name               = "vm-${local.name_suffix}-01"
  tags = {
    environment = var.environment
    project     = var.project
    managed_by  = "terraform"
    repo        = var.repo
  }
  region_codes = { us-east-1 = "use1", us-east-2 = "use2", us-west-2 = "usw2" }
  region       = local.region_codes[var.region]
}
