# Key rings in Cloud KMS. A key ring can't be deleted (Cloud KMS keeps every key ring and
# key name for good): removing one here only drops it from the state.
#
# The workspaces' keys (tenant keys) and Exchange signing keys are made by the data plane
# itself, one per workspace or signing pair, in their rings. Terraform makes the rings and
# their rights only; it never holds or names a workspace's key. A purge disables a
# workspace's keys and schedules their destruction.

data "google_storage_project_service_account" "this" {
  project = var.project_id
}

resource "google_kms_key_ring" "tenants" {
  project  = var.project_id
  name     = "${local.ring_prefix}-tenants"
  location = var.region

  depends_on = [google_project_service.this]
}

# What the worker does to keys besides using them: create one per workspace (finding it by
# name first), rotate it (on every deploy, and in an incident), and at a purge disable every
# version, stop its rotation, and schedule its destruction. A role of the project's, bound
# on this ring only.
resource "google_project_iam_custom_role" "tenant_keys_worker" {
  project     = var.project_id
  role_id     = "tenantKeysWorker_${local.role_suffix}"
  title       = "Tenant keys: the data plane worker (${google_kms_key_ring.tenants.name})"
  description = "Creates, rotates, disables and schedules the destruction of workspaces' keys. levelplane-neo docs/specs/v3-tenant-keys.md §6."
  permissions = [
    "cloudkms.cryptoKeys.create",
    "cloudkms.cryptoKeys.get",
    "cloudkms.cryptoKeys.list",
    # Setting the primary version (a rotation), and clearing the rotation schedule at a
    # purge, so no new enabled version appears after it.
    "cloudkms.cryptoKeys.update",
    "cloudkms.cryptoKeyVersions.create",
    "cloudkms.cryptoKeyVersions.get",
    "cloudkms.cryptoKeyVersions.list",
    # Disabling (a purge) and enabling (undoing an operator's mistake) a version.
    "cloudkms.cryptoKeyVersions.update",
    "cloudkms.cryptoKeyVersions.destroy",
  ]
}

resource "google_kms_key_ring_iam_member" "tenant_keys_worker" {
  key_ring_id = google_kms_key_ring.tenants.id
  role        = google_project_iam_custom_role.tenant_keys_worker.id
  member      = google_service_account.worker.member
}

# Encrypting and decrypting: the worker, the API (it starts workflows, encoding their
# input), and Cloud Storage, which encrypts each file with its workspace's key.
resource "google_kms_key_ring_iam_member" "tenant_keys_users" {
  for_each = {
    worker        = google_service_account.worker.member
    api           = local.members.api
    cloud-storage = data.google_storage_project_service_account.this.member
  }

  key_ring_id = google_kms_key_ring.tenants.id
  role        = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member      = each.value

  depends_on = [google_container_cluster.this]
}

# Exchange signing keys, apart from the tenant keys: the worker alone makes and uses them, and
# disables and destroys them at a workspace's purge. Neither the data plane's API nor the
# control plane can use them.
resource "google_kms_key_ring" "exchange_signing" {
  count = var.exchange_signing ? 1 : 0

  project  = var.project_id
  name     = "${local.ring_prefix}-exchange-signing"
  location = var.region

  depends_on = [google_project_service.this]
}

resource "google_project_iam_custom_role" "exchange_signing" {
  count = var.exchange_signing ? 1 : 0

  project = var.project_id
  role_id = "exchangeSigningWorker_${local.role_suffix}"
  title   = "Exchange workspace signing worker"
  permissions = [
    "cloudkms.cryptoKeys.create",
    "cloudkms.cryptoKeys.get",
    "cloudkms.cryptoKeys.list",
    "cloudkms.cryptoKeyVersions.destroy",
    "cloudkms.cryptoKeyVersions.get",
    "cloudkms.cryptoKeyVersions.list",
    "cloudkms.cryptoKeyVersions.update",
    "cloudkms.cryptoKeyVersions.useToSign",
    "cloudkms.cryptoKeyVersions.viewPublicKey",
  ]
}

resource "google_kms_key_ring_iam_member" "exchange_signing" {
  count = var.exchange_signing ? 1 : 0

  key_ring_id = google_kms_key_ring.exchange_signing[0].id
  role        = google_project_iam_custom_role.exchange_signing[0].name
  member      = google_service_account.worker.member
}

# A control plane here (self-hosted, air-gapped) can sign people's tokens in Cloud KMS: a key
# per data plane, which it makes in this ring, as its own Kubernetes service account alone.
locals {
  control_plane_signing = local.own_control_plane && var.control_plane_signing != null
}

resource "google_kms_key_ring" "control_plane_signing" {
  count = local.control_plane_signing ? 1 : 0

  project  = var.project_id
  name     = "${local.ring_prefix}-auth-signing"
  location = var.region

  depends_on = [google_project_service.this]
}

resource "google_project_iam_custom_role" "control_plane_signing" {
  count = local.control_plane_signing ? 1 : 0

  project = var.project_id
  role_id = coalesce(var.names.control_plane_signing_role, "controlPlaneSigning_${local.role_suffix}")
  title   = "Control plane signing"
  permissions = [
    "cloudkms.cryptoKeys.create",
    "cloudkms.cryptoKeyVersions.create",
    "cloudkms.cryptoKeyVersions.list",
    "cloudkms.cryptoKeyVersions.useToSign",
    "cloudkms.cryptoKeyVersions.viewPublicKey",
  ]
}

resource "google_kms_key_ring_iam_member" "control_plane_signing" {
  count = local.control_plane_signing ? 1 : 0

  key_ring_id = google_kms_key_ring.control_plane_signing[0].id
  role        = google_project_iam_custom_role.control_plane_signing[0].name
  member      = "${local.principal}/ns/${local.namespace}/sa/${local.service_accounts.control_plane_signing}"

  depends_on = [google_container_cluster.this]
}

# The link key (byoc): Levelplane's control plane signs your data plane's tokens with it,
# here in your project, so every signature is in your audit logs. Removing the binding or
# disabling the key's versions withdraws that, at once. The control plane adds a version
# when the key is due to rotate, and signs with the newest one it has published.
locals {
  link_key = var.mode == "byoc" && var.levelplane.control_plane_member != null
}

resource "google_kms_key_ring" "link" {
  count = local.link_key ? 1 : 0

  project  = var.project_id
  name     = "${local.ring_prefix}-link"
  location = var.region

  depends_on = [google_project_service.this]
}

# Named for the data plane: the control plane takes no key that isn't.
resource "google_kms_crypto_key" "link" {
  count = local.link_key ? 1 : 0

  name     = "auth-${var.levelplane.data_plane_id}"
  key_ring = google_kms_key_ring.link[0].id
  purpose  = "ASYMMETRIC_SIGN"

  version_template {
    algorithm = "EC_SIGN_P256_SHA256"
  }
}

# Reading the key's versions and their public halves, adding a version, and signing a
# digest: what the control plane does with it, and nothing else.
resource "google_project_iam_custom_role" "link" {
  count = local.link_key ? 1 : 0

  project = var.project_id
  role_id = "levelplaneLink_${local.role_suffix}"
  title   = "Levelplane's control plane: the link key"
  permissions = [
    "cloudkms.cryptoKeyVersions.create",
    "cloudkms.cryptoKeyVersions.list",
    "cloudkms.cryptoKeyVersions.useToSign",
    "cloudkms.cryptoKeyVersions.viewPublicKey",
  ]
}

resource "google_kms_crypto_key_iam_member" "link" {
  count = local.link_key ? 1 : 0

  crypto_key_id = google_kms_crypto_key.link[0].id
  role          = google_project_iam_custom_role.link[0].name
  member        = var.levelplane.control_plane_member
}

# Every use of a signing key in Cloud KMS's audit logs (Data Access, which is off by
# default), and of the workspaces' keys with them. The project's one setting for the service.
resource "google_project_iam_audit_config" "kms" {
  count = var.exchange_signing || local.control_plane_signing || local.link_key ? 1 : 0

  project = var.project_id
  service = "cloudkms.googleapis.com"

  audit_log_config {
    log_type = "DATA_READ"
  }
}
