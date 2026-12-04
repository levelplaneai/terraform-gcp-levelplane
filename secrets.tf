# The chart's secrets, in Secret Manager, each stored in the region only. External Secrets
# copies them into Kubernetes Secrets of the chart's namespace (cluster_manifests),
# refreshed every minute, as its own Kubernetes service account: each secret is granted to
# it alone.

locals {
  # Secret Manager IDs, <prefix>-<plane>-<what>. Terraform generates the random ones
  # (generate_secrets) and writes the ones you give it (var.secrets) to the -given secrets,
  # so writing one never replaces the other. With generate_secrets = false, you fill dp-app,
  # dp-web and cp-app yourself, and Terraform writes none of them.
  secrets = merge(
    {
      # Generated: collab-ticket-key, temporal-encryption-keys, temporal-encryption-key-id,
      # and the enrollment-code of an install with its own control plane.
      dp-app = "${local.secret_prefix}-dp-app"
      # Generated: web-session-key (the web app).
      dp-web = "${local.secret_prefix}-dp-web"
      # The DATABASE_URL, alone: Terraform's with database.create, else yours.
      dp-db = "${local.secret_prefix}-dp-db"
    },
    var.generate_secrets ? {
      # Given: enrollment-code (byoc), anthropic-api-key, smtp-password.
      dp-given = "${local.secret_prefix}-dp-given"
      # sandbox-token: the one random secret in Terraform's state.
      dp-sandbox = "${local.secret_prefix}-dp-sandbox"
    } : {},
    # password, Temporal's user: Terraform's with database.create, else yours.
    local.temporal ? { temporal-db = "${local.secret_prefix}-temporal-db" } : {},
    local.own_control_plane ? {
      # Generated: session-key (the control plane).
      cp-app = "${local.secret_prefix}-cp-app"
      # The DATABASE_URL, alone: Terraform's with database.create, else yours.
      cp-db = "${local.secret_prefix}-cp-db"
    } : {},
    # Given: oidc-client-secret.
    local.own_control_plane && var.generate_secrets ? { cp-given = "${local.secret_prefix}-cp-given" } : {},
    # Given: your OTLP endpoint's credentials, for Alloy.
    var.telemetry.otlp_auth == "none" ? {} : { monitoring-given = "${local.secret_prefix}-monitoring-given" },
  )

  # The Kubernetes Secrets External Secrets writes, <name>-<key>: from JSON secrets, a later
  # one's keys winning, or (the DATABASE_URLs) a key from a secret holding one value.
  external_secrets = { for k, sources in merge(
    {
      dp-app = concat(["dp-app"], var.generate_secrets ? ["dp-given"] : [])
      dp-web = ["dp-web"]
    },
    var.generate_secrets ? { dp-sandbox = ["dp-sandbox"] } : {},
    local.temporal ? { temporal-db = ["temporal-db"] } : {},
    local.own_control_plane ? { cp-app = concat(["cp-app"], var.generate_secrets ? ["cp-given"] : []) } : {},
  ) : "${var.name}-${k}" => [for s in sources : google_secret_manager_secret.this[s].secret_id] }
  external_secret_values = { for k in keys(local.databases_secrets) : "${var.name}-${k}" => {
    database-url = google_secret_manager_secret.this[k].secret_id
  } }
  databases_secrets = { for db, secret in local.databases : secret => db }
}

resource "google_secret_manager_secret" "this" {
  for_each = local.secrets

  project   = var.project_id
  secret_id = each.value

  # In the region only.
  replication {
    user_managed {
      replicas {
        location = var.region
      }
    }
  }

  labels = local.labels

  depends_on = [google_project_service.this]
}

# A binding per secret, so a reader of one install's secrets can't read another's in the
# same project.
resource "google_secret_manager_secret_iam_member" "external_secrets" {
  for_each = local.secrets

  project   = var.project_id
  secret_id = google_secret_manager_secret.this[each.key].secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = local.members.external_secrets

  # The workload identity pool exists once the project's first cluster does.
  depends_on = [google_container_cluster.this]
}

# The random secrets, generated on every run and sent through write-only arguments, so they
# never reach Terraform's state or plans. Each is written once, when its secret is made:
# after that, rotating one is yours (lpctl, or gcloud), and Terraform never writes it again.
ephemeral "random_password" "key" {
  for_each = toset(["web-session", "collab-ticket", "temporal", "session"])

  length = 32
  # Every printable ASCII character: 32 of them are about 209 random bits.
  override_special = "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~"
}

ephemeral "random_password" "enrollment_code" {
  # 43 base64url characters, as `lpe_` + Python's token_urlsafe(32).
  length           = 43
  override_special = "-_"
}

locals {
  # 32 bytes, base64url: the keys' form (`openssl rand -base64 32 | tr '+/' '-_'`).
  generated_key = {
    for k, p in ephemeral.random_password.key :
    k => replace(replace(base64encode(p.result), "+", "-"), "/", "_")
  }
  # Named by month, as lpctl names the keys it adds.
  temporal_key_id = formatdate("YYYY-MM", plantimestamp())
}

resource "google_secret_manager_secret_version" "data_plane_app" {
  count = var.generate_secrets ? 1 : 0

  secret = google_secret_manager_secret.this["dp-app"].id
  secret_data_wo = jsonencode(merge(
    {
      collab-ticket-key          = local.generated_key["collab-ticket"]
      temporal-encryption-keys   = "${local.temporal_key_id}=${base64encode(ephemeral.random_password.key["temporal"].result)}"
      temporal-encryption-key-id = local.temporal_key_id
    },
    # The control plane here registers its data plane with this code (controlPlane.bootstrap).
    # byoc: Levelplane's, given in var.secrets.
    local.own_control_plane ? { enrollment-code = "lpe_${ephemeral.random_password.enrollment_code.result}" } : {},
  ))
  secret_data_wo_version = 1
}

resource "google_secret_manager_secret_version" "data_plane_web" {
  count = var.generate_secrets ? 1 : 0

  secret                 = google_secret_manager_secret.this["dp-web"].id
  secret_data_wo         = jsonencode({ web-session-key = local.generated_key["web-session"] })
  secret_data_wo_version = 1
}

resource "google_secret_manager_secret_version" "control_plane_app" {
  count = var.generate_secrets && local.own_control_plane ? 1 : 0

  secret = google_secret_manager_secret.this["cp-app"].id
  # A Fernet key: changing it signs everyone out.
  secret_data_wo         = jsonencode({ session-key = local.generated_key["session"] })
  secret_data_wo_version = 1
}

# The sandbox token is the one random secret in the state: the chart needs its SHA-256 in
# its values on every apply, which an ephemeral token can't give. It only lets the worker
# call a sandbox's runtime, which the chart's NetworkPolicy lets no other pod reach.
resource "random_password" "sandbox_token" {
  count = var.generate_secrets ? 1 : 0

  length           = 43
  override_special = "-_"
}

resource "google_secret_manager_secret_version" "sandbox" {
  count = var.generate_secrets ? 1 : 0

  secret      = google_secret_manager_secret.this["dp-sandbox"].id
  secret_data = jsonencode({ sandbox-token = random_password.sandbox_token[0].result })
}

# What you give (var.secrets), each plane's in its own secret, written again only when
# secrets_version goes up. Written even empty: External Secrets fails on a secret with no
# version.
locals {
  given = merge(
    {
      dp-given = {
        for k, v in {
          enrollment-code   = var.secrets.enrollment_code
          anthropic-api-key = var.secrets.anthropic_api_key
          smtp-password     = var.secrets.smtp_password
        } : k => v if v != null
      }
    },
    local.own_control_plane ? {
      cp-given = {
        for k, v in { oidc-client-secret = var.secrets.oidc_client_secret } : k => v if v != null
      }
    } : {},
    var.telemetry.otlp_auth == "none" ? {} : {
      monitoring-given = {
        for k, v in {
          username    = var.secrets.otlp_username
          password    = var.secrets.otlp_password
          bearerToken = var.secrets.otlp_token
        } : k => v if v != null
      }
    },
  )
}

resource "google_secret_manager_secret_version" "given" {
  # Named apart from var.secrets, which is ephemeral: for_each can't take its keys.
  for_each = !var.generate_secrets ? toset([]) : toset(concat(
    ["dp-given"],
    local.own_control_plane ? ["cp-given"] : [],
    var.telemetry.otlp_auth == "none" ? [] : ["monitoring-given"],
  ))

  secret                 = google_secret_manager_secret.this[each.key].id
  secret_data_wo         = jsonencode(local.given[each.key])
  secret_data_wo_version = var.secrets_version
}
