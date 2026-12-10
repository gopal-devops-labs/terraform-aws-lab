# VPC with one public subnet. Unlike an Azure subnet, an AWS subnet has no
# internet access until the VPC has an internet gateway and the subnet's route
# table sends 0.0.0.0/0 to it.
resource "aws_vpc" "main" {
  #checkov:skip=CKV2_AWS_11: Lab shortcut. Flow logs cost money for log storage; a production VPC sends them to CloudWatch Logs or S3
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = var.vpc_name }
}

resource "aws_subnet" "vm_subnet" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = local.subnet_cidr
  availability_zone_id    = var.availability_zone_id # zone ID, not name: see variables.tf
  map_public_ip_on_launch = false                    # the VM gets a fixed Elastic IP instead
  tags                    = { Name = var.subnet_name }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = var.internet_gateway_name }
}

resource "aws_route_table" "vm_subnet" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = var.route_table_name }

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }
}

resource "aws_route_table_association" "vm_subnet" {
  subnet_id      = aws_subnet.vm_subnet.id
  route_table_id = aws_route_table.vm_subnet.id
}

# Security group: the counterpart of the Azure NSG. It's stateful (replies are
# allowed automatically) and attaches to the VM's network interface, not the subnet.
resource "aws_security_group" "vm" {
  #checkov:skip=CKV2_AWS_5: Attached to the VM's network interface in the linux_vm module, which Checkov can't follow across modules
  name        = var.security_group_name
  description = "SSH from the allowed CIDR only; outbound HTTP and HTTPS for package updates"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = var.security_group_name }
}

resource "aws_vpc_security_group_ingress_rule" "ssh" {
  security_group_id = aws_security_group.vm.id
  description       = "SSH from the allowed CIDR"
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
  cidr_ipv4         = var.allowed_ssh_cidr
}

# Outbound is limited to HTTP and HTTPS (apt, snap). DNS to the VPC resolver and
# time sync to the Amazon Time Sync Service aren't filtered by security groups.
resource "aws_vpc_security_group_egress_rule" "web" {
  for_each          = toset(["80", "443"])
  security_group_id = aws_security_group.vm.id
  description       = "Outbound TCP ${each.key}"
  ip_protocol       = "tcp"
  from_port         = tonumber(each.key)
  to_port           = tonumber(each.key)
  cidr_ipv4         = "0.0.0.0/0"
}

# Every VPC comes with a default security group that allows traffic between its
# members. Taking it over with no rules leaves it empty, so nothing can use it by accident.
resource "aws_default_security_group" "default" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "${var.vpc_name}-default-unused" }
}

locals {
  subnet_cidr = cidrsubnet(var.vpc_cidr, 8, 1) # 10.10.0.0/16 -> 10.10.1.0/24, as in the Azure lab
}
