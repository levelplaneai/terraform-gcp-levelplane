# The VPC: made here (network.create), or yours. Nodes have no public IPs; byoc and
# self-hosted installs reach the internet (models, Levelplane's control plane and relay,
# ClamAV's CDN, GHCR) through Cloud NAT, and every install reaches Google's APIs (Cloud KMS,
# Secret Manager, Cloud Storage, Vertex AI, Artifact Registry) without it, through Private
# Google Access.

locals {
  network_id          = var.network.create ? google_compute_network.this[0].id : var.network.network_id
  subnetwork_id       = var.network.create ? google_compute_subnetwork.nodes[0].id : var.network.subnetwork_id
  pods_range_name     = var.network.create ? "pods" : var.network.pods_range_name
  services_range_name = var.network.create ? "services" : var.network.services_range_name
  # The pods' addresses: whose X-Forwarded-For the control plane believes (Traefik's and the
  # web app's).
  pod_cidr = var.network.create ? var.network.cidrs.pods : one([
    for r in data.google_compute_subnetwork.yours[0].secondary_ip_range : r.ip_cidr_range if r.range_name == var.network.pods_range_name
  ])
}

data "google_compute_subnetwork" "yours" {
  count = var.network.create ? 0 : 1

  self_link = var.network.subnetwork_id
}

resource "google_compute_network" "this" {
  count = var.network.create ? 1 : 0

  project                 = var.project_id
  name                    = local.network_name
  auto_create_subnetworks = false
  routing_mode            = "REGIONAL"

  depends_on = [google_project_service.this]
}

# Nodes, with secondary ranges for GKE's pods and services (a VPC-native cluster).
resource "google_compute_subnetwork" "nodes" {
  count = var.network.create ? 1 : 0

  project       = var.project_id
  name          = "${local.network_name}-nodes"
  region        = var.region
  network       = google_compute_network.this[0].id
  ip_cidr_range = var.network.cidrs.nodes
  # Private nodes reach Google's APIs without NAT.
  private_ip_google_access = true

  secondary_ip_range {
    range_name    = "pods"
    ip_cidr_range = var.network.cidrs.pods
  }
  secondary_ip_range {
    range_name    = "services"
    ip_cidr_range = var.network.cidrs.services
  }

  log_config {
    aggregation_interval = "INTERVAL_5_MIN"
    flow_sampling        = 0.1
  }
}

# The Envoy proxies of regional application load balancers, which keep TLS in the region.
# Traefik's load balancer is a network one, which needs none.
resource "google_compute_subnetwork" "proxy_only" {
  count = var.network.create && var.network.cidrs.proxy_only != null ? 1 : 0

  project       = var.project_id
  name          = "${local.network_name}-proxy-only"
  region        = var.region
  network       = google_compute_network.this[0].id
  ip_cidr_range = var.network.cidrs.proxy_only
  purpose       = "REGIONAL_MANAGED_PROXY"
  role          = "ACTIVE"
}

resource "google_compute_router" "this" {
  count = var.network.create && local.internet ? 1 : 0

  project = var.project_id
  name    = local.network_name
  region  = var.region
  network = google_compute_network.this[0].id
}

resource "google_compute_router_nat" "this" {
  count = var.network.create && local.internet ? 1 : 0

  project                            = var.project_id
  name                               = local.network_name
  region                             = var.region
  router                             = google_compute_router.this[0].name
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "LIST_OF_SUBNETWORKS"

  subnetwork {
    name                    = google_compute_subnetwork.nodes[0].id
    source_ip_ranges_to_nat = ["ALL_IP_RANGES"]
  }

  log_config {
    enable = true
    filter = "ERRORS_ONLY"
  }
}

# Private services access: Google-managed services (Cloud SQL) get private IPs from this
# range, reached from the VPC through a peering. Nothing in the database is public.
resource "google_compute_global_address" "private_services" {
  count = var.network.create && var.database.create ? 1 : 0

  project       = var.project_id
  name          = "${local.network_name}-private-services"
  network       = google_compute_network.this[0].id
  purpose       = "VPC_PEERING"
  address_type  = "INTERNAL"
  address       = split("/", var.network.cidrs.private_services)[0]
  prefix_length = tonumber(split("/", var.network.cidrs.private_services)[1])
}

resource "google_service_networking_connection" "private_services" {
  count = var.network.create && var.database.create ? 1 : 0

  network                 = google_compute_network.this[0].id
  service                 = "servicenetworking.googleapis.com"
  reserved_peering_ranges = [google_compute_global_address.private_services[0].name]
  # Removing the peering fails while any Cloud SQL instance still uses it; abandon it on
  # destroy instead, and the VPC's deletion removes it.
  deletion_policy = "ABANDON"

  depends_on = [google_project_service.this]
}
