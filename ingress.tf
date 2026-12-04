# The entry: a static regional address for Traefik's load balancer (a network load balancer,
# so TLS ends in the cluster, in the region, with certificates from cert-manager). Internal
# in air-gapped installs. Every hostname points at it.

locals {
  ingress_hostnames = var.ingress == null ? [] : compact([
    var.ingress.web_hostname,
    local.own_control_plane ? var.ingress.control_plane_hostname : null,
    local.own_control_plane ? var.ingress.exchange_relay_hostname : null,
    var.ingress.public_api_hostname,
  ])
  ingress_ip = one(google_compute_address.ingress[*].address)
  # cert-manager's issuer: yours, or Let's Encrypt where the install reaches it.
  cluster_issuer = try(var.ingress.cluster_issuer, null) != null ? var.ingress.cluster_issuer : (local.internet ? "letsencrypt" : null)
}

resource "google_compute_address" "ingress" {
  count = var.ingress == null ? 0 : 1

  project      = var.project_id
  name         = "${var.name}-ingress"
  region       = var.region
  address_type = local.internet ? "EXTERNAL" : "INTERNAL"
  network_tier = local.internet ? "PREMIUM" : null
  subnetwork   = local.internet ? null : local.subnetwork_id
  labels       = local.labels

  depends_on = [google_project_service.this]
}

resource "google_dns_record_set" "hostnames" {
  for_each = try(var.ingress.dns_zone, null) == null ? toset([]) : toset(local.ingress_hostnames)

  project      = var.project_id
  managed_zone = var.ingress.dns_zone
  name         = "${each.key}."
  type         = "A"
  ttl          = 300
  rrdatas      = [local.ingress_ip]
}
