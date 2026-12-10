output "ssh_command" {
  description = "Command to SSH into the VM"
  value       = "ssh ${module.linux_vm.admin_username}@${module.linux_vm.public_ip}"
}
