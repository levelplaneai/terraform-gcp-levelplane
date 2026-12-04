# The data plane's Postgres, Temporal's beside it (the chart's bundled Temporal creates its
# two databases as its own user), and the control plane's where it runs here. A private IP
# only, from the VPC's private services range, and TLS required.

locals {
  database_host = var.database.create ? google_sql_database_instance.this[0].private_ip_address : var.database.host

  # Each app's database and user, and the secret holding its DATABASE_URL.
  databases = merge(
    { data_plane = "dp-db" },
    local.own_control_plane ? { control_plane = "cp-db" } : {},
  )
  temporal = var.database.temporal
}

resource "google_sql_database_instance" "this" {
  count = var.database.create ? 1 : 0

  project             = var.project_id
  name                = var.name
  region              = var.region
  database_version    = "POSTGRES_18"
  deletion_protection = var.database.deletion_protection

  settings {
    edition           = "ENTERPRISE"
    tier              = var.database.tier
    availability_type = var.database.availability_type # REGIONAL: a standby in another zone
    disk_type         = "PD_SSD"
    disk_size         = var.database.disk_size_gb
    disk_autoresize   = true
    # Also blocks deletion from the console and gcloud, not only from Terraform.
    deletion_protection_enabled = var.database.deletion_protection

    # Private IP only, from the VPC's private services range; connections must use TLS.
    ip_configuration {
      ipv4_enabled    = false
      private_network = local.network_id
      ssl_mode        = "ENCRYPTED_ONLY"
    }

    backup_configuration {
      enabled = true
      # Backups stay in the region (the default can be multi-region).
      location                       = var.region
      start_time                     = "07:00" # UTC
      point_in_time_recovery_enabled = true
      transaction_log_retention_days = var.database.point_in_time_recovery_days
      backup_retention_settings {
        retained_backups = var.database.backup_retention_days
        retention_unit   = "COUNT"
      }
    }

    maintenance_window {
      day          = 7 # Sunday
      hour         = 8 # UTC
      update_track = "stable"
    }

    insights_config {
      query_insights_enabled  = true
      record_application_tags = true
      # Client IPs are pod IPs: no use, and personal data in some readings.
      record_client_address = false
    }

    user_labels = local.labels
  }

  # The instance's private IP needs the private services peering in place.
  depends_on = [google_project_service.this, google_service_networking_connection.private_services]
}

resource "google_sql_database" "this" {
  for_each = var.database.create ? local.databases : {}

  project  = var.project_id
  instance = google_sql_database_instance.this[0].name
  name     = each.key
}

# One user per database, so a leaked control plane URL can't read data plane content.
# Built-in Cloud SQL users are not superusers and have no BYPASSRLS: row-level security
# holds for them. Temporal's user makes its own databases (cloudsqlsuperuser may).
#
# The passwords never reach Terraform's state or plans: they're ephemeral, sent only
# through write-only arguments, and only when password_version changes. Raising the version
# rotates every password and secret in one apply.
locals {
  database_users = var.database.create ? merge(
    { for db, _ in local.databases : db => db },
    local.temporal ? { temporal = "temporal" } : {},
  ) : {}
}

ephemeral "random_password" "database" {
  for_each = local.database_users

  length  = 32
  special = false # the password goes into a URL unescaped
}

resource "google_sql_user" "this" {
  for_each = local.database_users

  project             = var.project_id
  instance            = google_sql_database_instance.this[0].name
  name                = each.value
  password_wo         = ephemeral.random_password.database[each.key].result
  password_wo_version = var.database.password_version
}

# The chart reads each DATABASE_URL from a Kubernetes Secret; External Secrets copies it from
# here (secrets.tf makes the secrets).
resource "google_secret_manager_secret_version" "database_url" {
  for_each = var.database.create ? local.databases : {}

  secret         = google_secret_manager_secret.this[each.value].id
  secret_data_wo = "postgresql+asyncpg://${google_sql_user.this[each.key].name}:${ephemeral.random_password.database[each.key].result}@${google_sql_database_instance.this[0].private_ip_address}:5432/${google_sql_database.this[each.key].name}?ssl=require"
  # The password is generated anew on every run, and only sent to the user when
  # password_version changes. A version created on its own (say, its secret renamed)
  # would hold a password the user doesn't have: raise password_version in that apply.
  secret_data_wo_version = var.database.password_version

  # A replaced user (new instance, new password) rewrites its URL in the same apply;
  # otherwise the secret would keep the old instance's IP and password.
  lifecycle {
    replace_triggered_by = [google_sql_user.this[each.key]]
  }
}

resource "google_secret_manager_secret_version" "temporal_password" {
  count = var.database.create && local.temporal ? 1 : 0

  secret                 = google_secret_manager_secret.this["temporal-db"].id
  secret_data_wo         = jsonencode({ password = ephemeral.random_password.database["temporal"].result })
  secret_data_wo_version = var.database.password_version

  lifecycle {
    replace_triggered_by = [google_sql_user.this["temporal"]]
  }
}
