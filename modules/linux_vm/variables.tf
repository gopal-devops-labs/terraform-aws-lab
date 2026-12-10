variable "instance_type" {
  description = "EC2 instance type"
  type        = string
}
variable "vm_name" {
  description = "Name of the VM (the instance's Name tag)"
  type        = string
}
variable "vm_image" {
  description = "Image to use: the owner's account ID and an AMI name pattern; the newest match is used"
  type = object({
    owner = string
    name  = string
  })
}
variable "nic_name" {
  description = "Name of the VM's network interface"
  type        = string
}
variable "pip_name" {
  description = "Name of the VM's Elastic IP"
  type        = string
}
variable "key_pair_name" {
  description = "Name of the EC2 key pair"
  type        = string
}
variable "admin_ssh_public_key" {
  description = "SSH public key for the VM. Set it in personal.auto.tfvars or with: export TF_VAR_admin_ssh_public_key=\"$(cat ~/.ssh/id_ed25519.pub)\""
  type        = string
}
variable "subnet_id" {
  description = "ID of the subnet for the VM"
  type        = string
}
variable "security_group_id" {
  description = "ID of the security group for the VM's network interface"
  type        = string
}
