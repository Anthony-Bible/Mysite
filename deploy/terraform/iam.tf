# Identity for the forum's Cloud SQL Auth Proxy sidecar. Separate from
# sre-bible-proxy and password-exchange-sql so each app's access can be
# revoked on its own.
resource "google_service_account" "proxy" {
  account_id   = "mysite-sql"
  display_name = "Mysite forum Cloud SQL Auth Proxy"
}

# Project-wide: this also allows dialling other instances in the project.
# Database roles and passwords are what actually scope access.
resource "google_project_iam_member" "cloudsql_client" {
  project = var.project_id
  role    = "roles/cloudsql.client"
  member  = "serviceAccount:${google_service_account.proxy.email}"
}

resource "google_service_account_iam_member" "workload_identity" {
  service_account_id = google_service_account.proxy.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.project_id}.svc.id.goog[${var.k8s_namespace}/${var.k8s_service_account}]"
}
