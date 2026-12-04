# The GKE cluster: an Autopilot cluster made here (cluster.create), or yours. Autopilot runs
# Workload Identity, which every pod's access to Google's APIs goes through (no key), and GKE
# Sandbox, whose gvisor RuntimeClass the agent's sandboxes run in.

locals {
  cluster_name     = coalesce(var.cluster.name, var.name)
  cluster_location = coalesce(var.cluster.location, var.region)
  cluster          = var.cluster.create ? google_container_cluster.this[0] : data.google_container_cluster.yours[0]
  # Reached through its DNS endpoint, where IAM decides who gets in.
  cluster_endpoint      = local.cluster.control_plane_endpoints_config[0].dns_endpoint_config[0].endpoint
  dns_endpoint_external = coalesce(var.cluster.dns_endpoint_external, local.internet)
}

data "google_container_cluster" "yours" {
  count = var.cluster.create ? 0 : 1

  project  = var.project_id
  name     = local.cluster_name
  location = local.cluster_location
}

# Nodes run as their own account with only what nodes need (logs, metrics, pulling images
# it is granted), instead of the Compute Engine default account, which is a project Editor.
resource "google_service_account" "nodes" {
  count = var.cluster.create ? 1 : 0

  project      = var.project_id
  account_id   = "gke-nodes-${local.suffix}"
  display_name = "GKE nodes (${local.cluster_name})"

  depends_on = [google_project_service.this]
}

resource "google_project_iam_member" "nodes" {
  count = var.cluster.create ? 1 : 0

  project = var.project_id
  role    = "roles/container.defaultNodeServiceAccount"
  member  = google_service_account.nodes[0].member
}

resource "google_container_cluster" "this" {
  count = var.cluster.create ? 1 : 0

  project  = var.project_id
  name     = local.cluster_name
  location = local.cluster_location # regional: control plane and nodes spread across zones

  enable_autopilot    = true
  deletion_protection = var.cluster.deletion_protection

  network    = local.network_id
  subnetwork = local.subnetwork_id
  ip_allocation_policy {
    cluster_secondary_range_name  = local.pods_range_name
    services_secondary_range_name = local.services_range_name
  }

  release_channel {
    channel = var.cluster.release_channel
  }

  # No public IPs anywhere. People and Terraform reach the control plane through its DNS
  # endpoint, where Google IAM decides who gets in; there is no IP allowlist to maintain.
  private_cluster_config {
    enable_private_nodes    = true
    enable_private_endpoint = true
  }
  # Required with a private endpoint. No networks listed: the IP endpoint is reachable
  # only from the cluster's own subnet; the DNS endpoint is unaffected (IAM decides).
  master_authorized_networks_config {
    gcp_public_cidrs_access_enabled = false
  }
  control_plane_endpoints_config {
    dns_endpoint_config {
      allow_external_traffic = local.dns_endpoint_external
    }
  }

  gateway_api_config {
    channel = "CHANNEL_STANDARD"
  }

  cluster_autoscaling {
    auto_provisioning_defaults {
      service_account = google_service_account.nodes[0].email
      oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]
    }
  }

  dynamic "maintenance_policy" {
    for_each = var.cluster.maintenance_window == null ? [] : [var.cluster.maintenance_window]
    content {
      recurring_window {
        start_time = maintenance_policy.value.start_time
        end_time   = maintenance_policy.value.end_time
        recurrence = maintenance_policy.value.recurrence
      }
    }
  }

  resource_labels = local.labels

  depends_on = [google_project_iam_member.nodes, google_project_service.this]
}
