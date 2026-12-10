output "admin_username" {
  description = "User to SSH in as"
  value       = local.admin_username
}
output "public_ip" {
  description = "The VM's Elastic IP address"
  value       = aws_eip.vm.public_ip
}
output "instance_id" {
  description = "ID of the EC2 instance"
  value       = aws_instance.linux_vm.id
}
