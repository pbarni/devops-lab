packer {
  required_plugins {
    amazon = {
      version = ">= 1.8.4"
      source  = "github.com/hashicorp/amazon"
    }
    ansible = {
      version = ">= 1.1.4"
      source  = "github.com/hashicorp/ansible"
    }
  }
}

variable "aws_region" {
  type    = string
  default = "eu-north-1"
}

source "amazon-ebs" "ubuntu" {
  ami_name               = "logging-base-{{timestamp}}"
  instance_type          = "t3.micro"
  region                 = var.aws_region
  skip_region_validation = true
  ssh_username           = "ubuntu"

  source_ami_filter {
    filters = {
      name                = "ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"
      root-device-type    = "ebs"
      virtualization-type = "hvm"
    }
    most_recent = true
    owners      = ["099720109477"] # Canonical
  }

  tags = {
    Name    = "logging-base"
    Project = "server-logging-infra"
  }
}

build {
  sources = ["source.amazon-ebs.ubuntu"]

  # Wait for Ubuntu's first-boot background updates to finish before running apt
  provisioner "shell" {
    inline = ["cloud-init status --wait || true"]
  }

  provisioner "ansible" {
    playbook_file    = "./ansible/playbook.yml"
    ansible_env_vars = ["ANSIBLE_HOST_KEY_CHECKING=False"]
  }
}