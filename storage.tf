# The files bucket: each workspace under its own prefix, every object encrypted by Cloud
# Storage with its workspace's key, which the data plane names on each write. The bucket has
# no default key: an object never falls back to Google's. And, where the relay runs here,
# its bucket for file chunks: ciphertext encrypted to keys the relay never holds, under
# Google's encryption, each gone with its envelope or by the age rule.

locals {
  files_bucket = var.files.create ? google_storage_bucket.this["files"].name : var.files.bucket
  relay_bucket = local.own_control_plane ? google_storage_bucket.this["relay"].name : null

  # Who manages the buckets' settings and IAM without reading objects: whoever runs
  # Terraform, by default.
  bucket_admins = var.files.admins != null ? var.files.admins : {
    terraform = endswith(data.google_client_openid_userinfo.me[0].email, ".gserviceaccount.com") ? "serviceAccount:${data.google_client_openid_userinfo.me[0].email}" : "user:${data.google_client_openid_userinfo.me[0].email}"
  }

  # The data plane's API and worker read and write files, and the costing worker its
  # requests and results beside them (Cloud Storage decrypts with the workspaces' keys for
  # any reader it lets in: no key rights of its own).
  files_users = merge(
    { api = local.members.api, worker = google_service_account.worker.member },
    { for m in google_service_account.costing_worker[*].member : "costing-worker" => m },
  )

  buckets = merge(
    var.files.create ? {
      files = {
        name             = var.files.bucket != null ? var.files.bucket : "${var.name}-files-${one(random_id.buckets[*].hex)}"
        soft_delete_days = var.files.soft_delete_days
        expire           = null
        users            = local.files_users
      }
    } : {},
    # The relay deletes each chunk with its envelope (7 days after the recipient acknowledged
    # it, 30 if never collected); the age rule catches any it couldn't. Nothing to restore.
    local.own_control_plane ? {
      relay = {
        name             = var.files.relay_bucket != null ? var.files.relay_bucket : "${var.name}-relay-${one(random_id.buckets[*].hex)}"
        soft_delete_days = 0
        expire           = { age_days = 40, prefixes = ["cell/relay/"] }
        users            = { relay = local.members.relay }
      }
    } : {},
  )
}

data "google_client_openid_userinfo" "me" {
  count = var.files.admins == null ? 1 : 0
}

# Bucket names are global: a random part keeps the module's own unique.
resource "random_id" "buckets" {
  count = (var.files.create && var.files.bucket == null) || (local.own_control_plane && var.files.relay_bucket == null) ? 1 : 0

  byte_length = 4
}

resource "google_storage_bucket" "this" {
  for_each = local.buckets

  project  = var.project_id
  name     = each.value.name
  location = var.region # never multi-region: the keys are regional
  labels   = local.labels

  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"

  # Files are immutable (never overwritten), so no versions; a deleted object stays
  # restorable this long, as the database's backups, but unreadable once its workspace's
  # key is disabled.
  versioning {
    enabled = false
  }
  soft_delete_policy {
    retention_duration_seconds = each.value.soft_delete_days * 24 * 60 * 60
  }

  # A backstop for what the app deletes itself: an object under these prefixes goes at
  # this age even if nothing deleted it (a relay chunk whose upload never committed).
  dynamic "lifecycle_rule" {
    for_each = each.value.expire == null ? [] : [each.value.expire]
    content {
      condition {
        age            = lifecycle_rule.value.age_days
        matches_prefix = lifecycle_rule.value.prefixes
      }
      action {
        type = "Delete"
      }
    }
  }

  # Holds your people's files: deleting a bucket that has any fails unless this is set.
  force_destroy = var.files.force_destroy

  depends_on = [google_project_service.this]
}

# Who may reach each bucket, authoritatively. A new bucket grants project viewers, editors
# and owners legacy roles (projectViewer: legacyObjectReader), and Cloud Storage decrypts
# with the workspace's key for any reader it lets in: project viewers could read every file.
# This policy replaces those, and since project roles carry no bucket rights of their own,
# it names what Terraform needs, none of it object reads.
data "google_iam_policy" "buckets" {
  for_each = local.buckets

  # The apps: the objects themselves.
  binding {
    role    = "roles/storage.objectUser"
    members = sort(values(each.value.users))
  }
  # Terraform's apply: the bucket's settings and IAM, and listing, creating and deleting
  # objects, never reading them (no storage.objects.get).
  binding {
    role    = "roles/storage.legacyBucketOwner"
    members = sort(values(local.bucket_admins))
  }
  # Terraform's plan: the bucket's settings only (storage.buckets.get), no objects.
  dynamic "binding" {
    for_each = length(var.files.viewers) == 0 ? [] : [1]
    content {
      role    = "roles/storage.bucketViewer"
      members = sort(values(var.files.viewers))
    }
  }
}

resource "google_storage_bucket_iam_policy" "this" {
  for_each = local.buckets

  bucket      = google_storage_bucket.this[each.key].name
  policy_data = data.google_iam_policy.buckets[each.key].policy_data

  # The workload identity pool exists once the project's first cluster does.
  depends_on = [google_container_cluster.this]
}

# Your own bucket (files.create = false): its policy stays yours; the apps are added to it.
resource "google_storage_bucket_iam_member" "yours" {
  for_each = var.files.create ? {} : local.files_users

  bucket = var.files.bucket
  role   = "roles/storage.objectUser"
  member = each.value

  depends_on = [google_container_cluster.this]
}
