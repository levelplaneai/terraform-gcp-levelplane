# Who reaches Google's APIs, through Workload Identity: no key anywhere.
#
# - The data plane's worker acts as a Google service account of its own (agent-<suffix>):
#   the workspaces' keys (keys.tf), the files (storage.tf), Exchange signing, and Vertex AI.
#   Only the worker's Kubernetes service account may act as it.
# - The data plane's API, the relay, External Secrets and the bundled monitoring are
#   granted directly, as their Kubernetes service accounts: never one the control plane
#   runs as, which must never use a workspace's key.
# - The costing worker, given its own account (costing_worker), reaches the files and
#   Vertex AI, and nothing else: not the agent's account, which may sign Exchange messages.

resource "google_service_account" "worker" {
  project      = var.project_id
  account_id   = "agent-${local.suffix}"
  display_name = "The agent's model calls (${local.suffix})"

  depends_on = [google_project_service.this]
}

resource "google_service_account_iam_member" "worker_workload_identity" {
  service_account_id = google_service_account.worker.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${local.workload_pool}[${local.namespace}/${local.service_accounts.worker}]"

  # The workload identity pool exists once the project's first cluster does.
  depends_on = [google_container_cluster.this]
}

# Claude on Vertex AI: the right to call models, and nothing else. The models themselves
# are enabled in the project's Model Garden by hand.
resource "google_project_iam_member" "worker_vertex_ai" {
  count = local.vertex_ai == null ? 0 : 1

  project = var.project_id
  role    = "roles/aiplatform.user"
  member  = google_service_account.worker.member

  depends_on = [google_project_service.this]
}

resource "google_service_account" "costing_worker" {
  count = var.costing_worker ? 1 : 0

  project      = var.project_id
  account_id   = "costing-${local.suffix}"
  display_name = "The costing worker's files and model calls (${local.suffix})"

  depends_on = [google_project_service.this]
}

resource "google_project_iam_member" "costing_worker_vertex_ai" {
  count = var.costing_worker && local.vertex_ai != null ? 1 : 0

  project = var.project_id
  role    = "roles/aiplatform.user"
  member  = google_service_account.costing_worker[0].member

  depends_on = [google_project_service.this]
}

resource "google_service_account_iam_member" "costing_worker_workload_identity" {
  count = var.costing_worker ? 1 : 0

  service_account_id = google_service_account.costing_worker[0].name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${local.workload_pool}[${local.namespace}/${local.service_accounts.costing_worker}]"

  depends_on = [google_container_cluster.this]
}
