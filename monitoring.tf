# Monitoring, in every install unless telemetry.enabled is false
# (docs/specs/v3-install-monitoring.md): Grafana Alloy collects the pods' logs, the cluster's
# metrics and the apps' traces, metrics and logs, and sends them to your OTLP endpoint
# (telemetry.otlp_endpoint) or to a Grafana stack the install runs itself: Loki, Tempo and
# Mimir, each on a bucket of its own, and Grafana at https://<web_hostname>/grafana. The
# install submodule installs them; this makes what they need in GCP.
locals {
  monitoring_namespace = "monitoring"
  bundled_monitoring   = var.telemetry.enabled && var.telemetry.otlp_endpoint == null
  # Each backend's bucket and the Kubernetes service account its pods run as.
  monitoring_backends = local.bundled_monitoring ? {
    logs    = { service_account = "loki" }
    traces  = { service_account = "tempo" }
    metrics = { service_account = "mimir" }
  } : {}
}

resource "random_id" "monitoring" {
  count = local.bundled_monitoring ? 1 : 0

  byte_length = 4
}

resource "google_storage_bucket" "monitoring" {
  for_each = local.monitoring_backends

  project  = var.project_id
  name     = "${var.name}-${each.key}-${random_id.monitoring[0].hex}"
  location = var.region
  labels   = local.labels

  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  # Each backend deletes what's older than telemetry.retention_days itself (its
  # compactor), so nothing needs restoring.
  soft_delete_policy {
    retention_duration_seconds = 0
  }
  # Monitoring data, not your records: it goes with the install.
  force_destroy = true

  depends_on = [google_project_service.this]
}

# Each backend reads and writes its own bucket, and nothing else.
resource "google_storage_bucket_iam_member" "monitoring" {
  for_each = local.monitoring_backends

  bucket = google_storage_bucket.monitoring[each.key].name
  role   = "roles/storage.objectAdmin"
  member = "${local.principal}/ns/${local.monitoring_namespace}/sa/${each.value.service_account}"

  depends_on = [google_container_cluster.this]
}
