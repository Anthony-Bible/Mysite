output "instance_connection_name" {
  description = "Connection name for the cloud-sql-proxy sidecar args"
  value       = data.google_sql_database_instance.shared.connection_name
}

output "proxy_gsa_email" {
  description = "GSA for the iam.gke.io/gcp-service-account annotation on KSA mysite"
  value       = google_service_account.proxy.email
}

output "database" {
  description = "Forum database name"
  value       = google_sql_database.forum.name
}
