# The newest image that matches the owner and name pattern, like "version = latest" on Azure.
data "aws_ami" "vm" {
  most_recent = true
  owners      = [var.vm_image.owner]

  filter {
    name   = "name"
    values = [var.vm_image.name]
  }
  filter {
    name   = "architecture"
    values = ["x86_64"]
  }
}

resource "aws_key_pair" "admin" {
  key_name   = var.key_pair_name
  public_key = var.admin_ssh_public_key
  tags       = { Name = var.key_pair_name }
}

# Network interface: the counterpart of the Azure NIC. The security group attaches here.
resource "aws_network_interface" "vm" {
  subnet_id       = var.subnet_id
  security_groups = [var.security_group_id]
  description     = "Primary network interface of ${var.vm_name}"
  tags            = { Name = var.nic_name }
}

resource "aws_instance" "linux_vm" {
  #checkov:skip=CKV_AWS_126: Detailed (1-minute) monitoring costs extra; basic 5-minute metrics are enough for a lab VM
  #checkov:skip=CKV2_AWS_41: The VM calls no AWS APIs, so an IAM role would only add permissions. Roadmap: a role for SSM Session Manager instead of SSH
  ami           = data.aws_ami.vm.id
  instance_type = var.instance_type
  key_name      = aws_key_pair.admin.key_name
  ebs_optimized = true
  monitoring    = false # detailed (1-minute) monitoring costs extra; basic 5-minute metrics are free
  tags          = { Name = var.vm_name }

  primary_network_interface {
    network_interface_id = aws_network_interface.vm.id
  }

  # IMDSv2 only: the instance metadata service requires a session token, which
  # blocks the SSRF-style credential theft that IMDSv1 allowed.
  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 8
    encrypted             = true # with the AWS-managed key (aws/ebs)
    delete_on_termination = true
  }

  lifecycle {
    # A new Ubuntu image is published every few weeks. Without this, each one
    # would make Terraform replace the VM. Rebuild on purpose with -replace.
    ignore_changes = [ami]
  }
}

# Elastic IP: the counterpart of the Azure static public IP.
resource "aws_eip" "vm" {
  domain            = "vpc"
  network_interface = aws_network_interface.vm.id
  tags              = { Name = var.pip_name }
  depends_on        = [aws_instance.linux_vm] # attach after the interface is in use by the VM
}

locals {
  admin_username = "ubuntu" # fixed by Canonical's AWS images; the key pair is installed for this user
}
