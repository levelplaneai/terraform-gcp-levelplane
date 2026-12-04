# Levelplane in your GCP project, as any install type (var.mode): what the levelplane chart
# needs from GCP, and the chart values that point it there (outputs.tf). Each of the network,
# the cluster, the database and the files bucket is made here or is yours (create = false).
#
# Nothing here runs in the cluster: the outputs give the controllers' Helm values and the
# manifests to apply (README), so a plan needs no access to Kubernetes, and Argo CD or Helm
# can own what runs there.

data "google_project" "this" {
  project_id = var.project_id
}

locals {
  labels = var.labels

  # byoc links to Levelplane's control plane and relay; the other modes run their own.
  own_control_plane = var.mode != "byoc"
  internet          = var.mode != "air-gapped"
  vertex_ai         = local.internet ? var.vertex_ai : null

  # Names (var.names adopts resources made under others).
  network_name  = coalesce(var.names.network, var.name)
  secret_prefix = coalesce(var.names.secrets, var.name)
  ring_prefix   = coalesce(var.names.key_rings, var.name)
  suffix        = coalesce(var.names.suffix, var.name)
  # Custom role IDs take letters, digits and underscores.
  role_suffix = replace(local.suffix, "-", "_")

  # The chart's names: <release>-levelplane, or the release's own name when it says
  # levelplane already (Helm's fullname, cut at 40 characters).
  namespace = var.kubernetes.namespace
  fullname = trimsuffix(substr(
    strcontains(var.kubernetes.release, "levelplane") ? var.kubernetes.release : "${var.kubernetes.release}-levelplane",
    0, 40,
  ), "-")
  service_accounts = {
    api                   = "${local.fullname}-data-plane-api"
    worker                = "${local.fullname}-data-plane-worker"
    costing_worker        = "${local.fullname}-costing-worker"
    relay                 = "${local.fullname}-relay"
    control_plane_signing = coalesce(try(var.control_plane_signing.service_account, null), "${local.fullname}-control-plane-signing")
  }

  # External Secrets' Kubernetes service account. GKE's identities are shared by every
  # cluster in a project, so it's named per install: another install in the project can't
  # read these secrets by running the same account.
  external_secrets_namespace = "external-secrets"
  external_secrets_account   = "external-secrets-${local.suffix}"

  # A Kubernetes service account as an IAM member, through Workload Identity: granted
  # directly, with no Google service account. The pool exists once the project's first
  # cluster does.
  workload_pool = "${var.project_id}.svc.id.goog"
  principal     = "principal://iam.googleapis.com/projects/${data.google_project.this.number}/locations/global/workloadIdentityPools/${local.workload_pool}/subject"
  members = {
    api              = "${local.principal}/ns/${local.namespace}/sa/${local.service_accounts.api}"
    relay            = "${local.principal}/ns/${local.namespace}/sa/${local.service_accounts.relay}"
    external_secrets = "${local.principal}/ns/${local.external_secrets_namespace}/sa/${local.external_secrets_account}"
  }
}

# The APIs the install uses. Several installs can share a project; one being destroyed must
# not turn an API off under the others.
resource "google_project_service" "this" {
  for_each = toset(concat(
    [
      "cloudkms.googleapis.com",
      "compute.googleapis.com",
      "container.googleapis.com",
      "monitoring.googleapis.com",
      "secretmanager.googleapis.com",
      "storage.googleapis.com",
    ],
    var.database.create ? ["servicenetworking.googleapis.com", "sqladmin.googleapis.com"] : [],
    local.vertex_ai == null ? [] : ["aiplatform.googleapis.com"],
  ))

  project            = var.project_id
  service            = each.value
  disable_on_destroy = false
}
