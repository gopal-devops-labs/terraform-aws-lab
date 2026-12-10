environment          = "dev"
appname              = "tflab"
project              = "terraform-aws-lab"
repo                 = "github.com/gopal-devops-labs/terraform-aws-lab"
region               = "us-east-2"
vpc_cidr             = "10.10.0.0/16"
availability_zone_id = "use2-az1"
instance_type        = "t3.micro"
# Canonical's account (099720109477) publishes the official Ubuntu images
vm_image = { owner = "099720109477", name = "ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*" }
