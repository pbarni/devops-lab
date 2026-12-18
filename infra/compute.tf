variable "web_count" {
  type    = number
  default = 1
}

# Automatically pick the newest AMI baked by Packer
data "aws_ami" "logging_base" {
  most_recent = true
  owners      = ["self"]

  filter {
    name   = "name"
    values = ["logging-base-*"]
  }
}

resource "aws_key_pair" "lab" {
  key_name   = "logging-lab-key"
  public_key = file(pathexpand("~/.ssh/logging-lab.pub"))
}

resource "aws_instance" "log_server" {
  ami                         = data.aws_ami.logging_base.id
  instance_type               = "t3.small"
  subnet_id                   = aws_subnet.public.id
  private_ip                  = "10.0.1.10"
  vpc_security_group_ids      = [aws_security_group.log_server.id]
  key_name                    = aws_key_pair.lab.key_name
  associate_public_ip_address = true
  user_data_replace_on_change = true

  root_block_device {
    volume_size = 16
    volume_type = "gp3"
  }

  user_data = templatefile("${path.module}/templates/log-server-init.sh.tftpl", {
    loki_config_b64     = base64encode(file("${path.module}/../logging/loki/loki-config.yaml"))
    datasources_b64     = base64encode(file("${path.module}/../logging/grafana/datasources.yml"))
    dashboards_yml_b64  = base64encode(file("${path.module}/../logging/grafana/dashboards.yml"))
    dashboard_json_b64  = base64encode(file("${path.module}/../logging/grafana/dashboards/web-logs.json"))
    vault_agent_hcl_b64 = base64encode(file("${path.module}/../secrets/agent.hcl"))
  })

  tags = { Name = "log-server" }
}

resource "aws_instance" "web_server" {
  count                       = var.web_count
  ami                         = data.aws_ami.logging_base.id
  instance_type               = "t3.micro"
  subnet_id                   = aws_subnet.public.id
  private_ip                  = "10.0.1.${20 + count.index}"
  vpc_security_group_ids      = [aws_security_group.web_server.id]
  key_name                    = aws_key_pair.lab.key_name
  associate_public_ip_address = true
  user_data_replace_on_change = true
  depends_on                  = [aws_instance.log_server]

  user_data = templatefile("${path.module}/templates/web-server-init.sh.tftpl", {
    log_server_ip = aws_instance.log_server.private_ip
    server_name   = count.index == 0 ? "web" : "web-${count.index + 1}"
  })

  tags = {
    Name = count.index == 0 ? "web-server" : "web-server-${count.index + 1}"
  }
}
