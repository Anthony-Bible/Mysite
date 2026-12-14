# The instance is owned by sre-bible's Terraform (sre-bible ADR 0015). Read it
# only: this state must never be able to modify or destroy it. Never add a
# google_sql_database_instance resource here.
data "google_sql_database_instance" "shared" {
  name = var.instance_name
}

resource "google_sql_database" "forum" {
  instance = data.google_sql_database_instance.shared.name
  name     = "forum"

  # Holds the forum's users and posts. Remove this deliberately (and back up
  # first) to tear down.
  lifecycle {
    prevent_destroy = true
  }
}

# Deliberately no google_sql_user: Cloud SQL makes every API-created user a
# member of cloudsqlsuperuser, which can read every database on the shared
# instance. The forum's roles (forum_owner NOLOGIN, forum_app LOGIN with
# CONNECTION LIMIT 2 and only SELECT/INSERT) are created in SQL by
# forum/scripts/mysql-to-postgres.sh bootstrap. See forum/docs/mysql-to-postgres.md.
