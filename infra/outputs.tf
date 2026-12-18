output "grafana_url" {
  value = "http://${aws_instance.log_server.public_ip}:3000"
}

output "web_urls" {
  value = [for w in aws_instance.web_server : "http://${w.public_ip}"]
}

output "web_ips" {
  value = aws_instance.web_server[*].public_ip
}

output "get_grafana_password_cmd" {
  value = "ssh -i ~/.ssh/logging-lab ubuntu@${aws_instance.log_server.public_ip} \"docker exec grafana cat /vault/secrets/grafana_password\""
}
