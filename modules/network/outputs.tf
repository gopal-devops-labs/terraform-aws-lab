output "vpc_id" {
  description = "ID of the VPC"
  value       = aws_vpc.main.id
}
output "subnet_id" {
  description = "ID of the subnet, ready for public traffic"
  value       = aws_subnet.vm_subnet.id
  # An Elastic IP can't be attached until the VPC has an internet gateway, so
  # the subnet counts as ready only after the gateway and its route exist.
  depends_on = [aws_internet_gateway.main, aws_route_table_association.vm_subnet]
}
output "security_group_id" {
  description = "ID of the VM's security group"
  value       = aws_security_group.vm.id
}
