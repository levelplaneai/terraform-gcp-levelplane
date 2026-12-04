module "kubernetes" {
  source = "./modules/kubernetes"
  count  = var.chart_values ? 1 : 0

  cloud             = "gcp"
  mode              = var.mode
  name              = var.name
  namespace         = local.namespace
  region            = var.region
  pod_cidr          = local.pod_cidr
  control_plane_url = var.levelplane.control_plane_url
  relay_url         = var.levelplane.relay_url
  files_bucket      = local.files_bucket
  database_host     = local.database_host
  bundled_temporal  = local.temporal
  gcp = {
    project_id                       = var.project_id
    tenant_keys_key_ring             = google_kms_key_ring.tenants.id
    exchange_signing_key_ring        = one(google_kms_key_ring.exchange_signing[*].id)
    worker_service_account           = google_service_account.worker.email
    costing_worker_service_account   = one(google_service_account.costing_worker[*].email)
    relay_bucket                     = local.relay_bucket
    external_secrets_service_account = local.external_secrets_account
    vertex_ai                        = local.vertex_ai
    control_plane_signing = local.control_plane_signing ? {
      key_ring        = google_kms_key_ring.control_plane_signing[0].id
      service_account = local.service_accounts.control_plane_signing
    } : null
    ingress_ip     = local.ingress_ip
    internal_ip    = !local.internet
    cluster_issuer = local.cluster_issuer
  }
  external_secrets       = local.external_secrets
  external_secret_values = local.external_secret_values
  anthropic_api          = local.internet && var.vertex_ai == null
  sign_in                = local.own_control_plane ? var.sign_in : null
  first_workspace        = local.own_control_plane ? var.first_workspace : null
  email = var.email == null ? null : {
    from_address  = var.email.from_address
    smtp_host     = var.email.host
    smtp_port     = var.email.port
    smtp_security = var.email.security
    smtp_username = var.email.username
    # smtp-password, in dp-given beside the data plane's other given secrets.
    secret = "dp-app"
  }
  ingress = var.ingress == null ? null : {
    web_hostname            = var.ingress.web_hostname
    control_plane_hostname  = local.own_control_plane ? var.ingress.control_plane_hostname : null
    exchange_relay_hostname = local.own_control_plane ? var.ingress.exchange_relay_hostname : null
    public_api_hostname     = var.ingress.public_api_hostname
  }
  image_registry = var.image_registry
  clamav_mirror  = var.clamav_mirror
  monitoring = {
    enabled        = var.telemetry.enabled
    otlp_endpoint  = var.telemetry.otlp_endpoint
    otlp_auth      = var.telemetry.otlp_auth
    retention_days = var.telemetry.retention_days
    buckets        = { for k, b in google_storage_bucket.monitoring : k => b.name }
    secret         = try(google_secret_manager_secret.this["monitoring-given"].secret_id, null)
  }
  # GKE Sandbox has its own gvisor RuntimeClass.
  sandbox_runtime_class = false
  sandbox_secret        = var.generate_secrets ? "dp-sandbox" : "dp-app"
  # A digest of a random token says nothing of it: it's in the chart's values and pod specs.
  sandbox_token_sha256 = var.generate_secrets ? nonsensitive(sha256(random_password.sandbox_token[0].result)) : var.sandbox_token_sha256
}

data "google_client_config" "this" {}

output "helm_values" {
  description = "Values for the levelplane chart: the GCP services above, and the Kubernetes Secrets External Secrets writes. Add your own (clamav, telemetry...) beside them: helm install ... -f <(terraform output -raw helm_values) -f yours.yaml."
  value       = one(module.kubernetes[*].helm_values)
}

output "cluster_manifests" {
  description = "Apply after External Secrets and cert-manager are installed and before the chart: the namespace, the secret store and its ExternalSecrets, and the Let's Encrypt issuer. kubectl apply -f <(terraform output -raw cluster_manifests)."
  value       = one(module.kubernetes[*].cluster_manifests)
}

output "external_secrets_values" {
  description = "Values for the external-secrets chart, in the external-secrets namespace: its service account is the one Secret Manager grants each secret to."
  value       = one(module.kubernetes[*].external_secrets_values)
}

output "traefik_values" {
  description = "Values for the traefik chart, in the traefik namespace: its load balancer takes the module's address."
  value       = var.ingress == null ? null : one(module.kubernetes[*].traefik_values)
}

output "cert_manager_values" {
  description = "Values for the jetstack/cert-manager chart, in the cert-manager namespace."
  value       = var.ingress == null ? null : one(module.kubernetes[*].cert_manager_values)
}

output "kubernetes" {
  description = "The cluster's API, for the helm provider that the install submodule uses: provider \"helm\" { kubernetes = module.levelplane.kubernetes }. Its DNS endpoint, with your Google credentials' access token."
  value = {
    host  = "https://${local.cluster_endpoint}"
    token = data.google_client_config.this.access_token
  }
  sensitive = true
}

output "install" {
  description = "What the install submodule (modules/install) puts in the cluster."
  value = !var.chart_values ? null : {
    namespace        = local.namespace
    release          = var.kubernetes.release
    helm_values      = module.kubernetes[0].helm_values
    manifests        = module.kubernetes[0].manifests
    controllers      = module.kubernetes[0].controllers
    monitoring       = module.kubernetes[0].monitoring_releases
    external_secrets = module.kubernetes[0].external_secrets_values
    ingress          = var.ingress != null
    traefik          = var.ingress == null ? null : module.kubernetes[0].traefik_values
    cert_manager     = var.ingress == null ? null : module.kubernetes[0].cert_manager_values
  }
}

output "cluster_name" {
  description = "gcloud container clusters get-credentials <cluster_name> --location <cluster_location> --dns-endpoint."
  value       = local.cluster_name
}

output "cluster_location" {
  value = local.cluster_location
}

output "cluster_dns_endpoint" {
  description = "The cluster's API, for kubectl and Argo CD: IAM decides who gets in."
  value       = local.cluster_endpoint
}

output "node_service_account" {
  description = "The IAM member the cluster's nodes run as: grant it read access to image_registry."
  value       = one(google_service_account.nodes[*].member)
}

output "network_id" {
  value = local.network_id
}

output "database_instance" {
  value = one(google_sql_database_instance.this[*].name)
}

output "database_host" {
  value = local.database_host
}

output "database_url_secrets" {
  description = "The Secret Manager secret holding each app's DATABASE_URL, by database."
  value       = { for db, secret in local.databases : db => google_secret_manager_secret.this[secret].secret_id }
}

output "files_bucket" {
  value = local.files_bucket
}

output "relay_bucket" {
  value = local.relay_bucket
}

output "worker_service_account" {
  description = "The Google service account the data plane's worker acts as: the chart's serviceAccount.annotations iam.gke.io/gcp-service-account."
  value       = google_service_account.worker.email
}

output "costing_worker_service_account" {
  description = "The costing worker's Google service account: the chart's costingWorker.serviceAccount.annotations iam.gke.io/gcp-service-account."
  value       = one(google_service_account.costing_worker[*].email)
}

output "external_secrets_service_account" {
  description = "The Kubernetes service account (namespace/name) External Secrets runs as: Secret Manager grants it each secret."
  value       = "${local.external_secrets_namespace}/${local.external_secrets_account}"
}

output "key_rings" {
  description = "The key rings, for the chart: the workspaces' keys (dataPlane.keys.gcpKms.keyRing), Exchange signing (dataPlane.exchange.kmsSigningKeyRing), and the control plane's signing (controlPlane.auth.kmsSigningKeyRing)."
  value = {
    tenant_keys           = google_kms_key_ring.tenants.id
    exchange_signing      = one(google_kms_key_ring.exchange_signing[*].id)
    control_plane_signing = one(google_kms_key_ring.control_plane_signing[*].id)
  }
}

output "link_key" {
  description = "The link key, for Levelplane: its control plane signs your data plane's tokens with it."
  value       = one(google_kms_crypto_key.link[*].id)
}

output "secrets" {
  description = "The Secret Manager secrets of the install, by name. The README lists the keys you fill."
  value       = { for k, s in google_secret_manager_secret.this : k => s.secret_id }
}

output "ingress_ip" {
  description = "The address every hostname points at."
  value       = local.ingress_ip
}

output "dns_records" {
  description = "Records to create at your DNS provider, unless made in Cloud DNS here (ingress.dns_zone)."
  value = try(var.ingress.dns_zone, null) != null ? [] : [
    for h in local.ingress_hostnames : { name = h, type = "A", data = local.ingress_ip }
  ]
}

output "images" {
  description = "The images that cluster_manifests, the controllers and monitoring run. An air-gapped install copies them to image_registry, with the chart's images."
  value       = one(module.kubernetes[*].images)
}
