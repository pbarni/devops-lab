output "grafana_url" {
  value = "http://${aws_instance.log_server.public_ip}:3000"
}

output "web_url" {
  value = "http://${aws_instance.web_server.public_ip}"
}

output "get_grafana_password_cmd" {
  value = "ssh -i ~/.ssh/logging-lab ubuntu@${aws_instance.log_server.public_ip} \"docker exec grafana cat /vault/secrets/grafana_password\""
}

output "ssh_web_server" {
  value = "ssh -i ~/.ssh/logging-lab ubuntu@${aws_instance.web_server.public_ip}"
}