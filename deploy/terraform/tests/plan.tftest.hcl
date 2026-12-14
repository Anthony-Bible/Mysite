# Contract tests for the Mysite forum Cloud SQL Terraform. Providers are
# mocked, so this runs offline: `terraform test` from deploy/terraform.

mock_provider "google" {
  override_data {
    target = data.google_sql_database_instance.shared
    values = {
      name            = "sre-bible"
      connection_name = "gen-lang-client-0479899208:us-central1:sre-bible"
    }
  }
  override_resource {
    target = google_service_account.proxy
    values = {
      email = "mysite-sql@gen-lang-client-0479899208.iam.gserviceaccount.com"
      name  = "projects/gen-lang-client-0479899208/serviceAccounts/mysite-sql@gen-lang-client-0479899208.iam.gserviceaccount.com"
    }
  }
}

run "forum_database_on_the_shared_instance" {
  command = plan

  assert {
    condition     = google_sql_database.forum.name == "forum" && google_sql_database.forum.instance == "sre-bible"
    error_message = "the forum database must be named forum and live on the shared sre-bible instance"
  }
}

run "proxy_identity_matches_the_k8s_manifests" {
  command = apply

  assert {
    condition     = google_service_account.proxy.account_id == "mysite-sql"
    error_message = "k8s/mysite.serviceaccount.yaml annotates mysite-sql@...; keep them in sync"
  }

  assert {
    condition     = google_project_iam_member.cloudsql_client.role == "roles/cloudsql.client"
    error_message = "the proxy GSA needs roles/cloudsql.client"
  }

  assert {
    condition     = google_service_account_iam_member.workload_identity.member == "serviceAccount:gen-lang-client-0479899208.svc.id.goog[default/mysite]"
    error_message = "Workload Identity must bind KSA default/mysite"
  }
}
