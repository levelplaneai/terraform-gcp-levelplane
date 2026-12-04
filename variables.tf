variable "mode" {
  description = <<-EOT
    The install type. byoc: the data plane only, linked to Levelplane's control plane, which
    signs people in. self-hosted: the control plane and the relay run here too, with your
    OIDC provider. air-gapped: as self-hosted, in a network with no internet access, with
    images from image_registry and no models.
  EOT
  type        = string
  default     = "byoc"

  validation {
    condition     = contains(["byoc", "self-hosted", "air-gapped"], var.mode)
    error_message = "mode is byoc, self-hosted or air-gapped."
  }
}

variable "project_id" {
  description = "The GCP project Levelplane runs in."
  type        = string
}

variable "region" {
  description = "The region of the network, the cluster, the database, the buckets and the keys: where your data stays."
  type        = string
}

variable "name" {
  description = "The prefix of every resource name: the network, the cluster, the database instance, the buckets, the secrets (<name>-...), the key rings, and the service accounts (gke-nodes-<name>, agent-<name>...)."
  type        = string
  default     = "levelplane"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,30}[a-z0-9]$", var.name))
    error_message = "name has 3 to 32 lowercase letters, digits and hyphens, and starts with a letter."
  }
  validation {
    condition     = length(coalesce(var.names.suffix, var.name)) <= 20
    error_message = "name has at most 20 characters, or names.suffix does: service account IDs (gke-nodes-<name>) have at most 30."
  }
}

variable "names" {
  description = <<-EOT
    Names that don't follow name, to adopt resources made before under other names: the
    network, the prefix of the secrets and of the key rings, the suffix of the service
    accounts (gke-nodes-<suffix>, agent-<suffix>, costing-<suffix>, and External Secrets'
    external-secrets-<suffix>) and of the custom roles, and the control plane signing role.
    Leave it empty in a new install.
  EOT
  type = object({
    network                    = optional(string)
    secrets                    = optional(string)
    key_rings                  = optional(string)
    suffix                     = optional(string)
    control_plane_signing_role = optional(string)
  })
  default = {}
}

variable "labels" {
  description = "Labels on every resource that takes them."
  type        = map(string)
  default     = {}
}

variable "kubernetes" {
  description = "The namespace and the Helm release name of the levelplane chart. Workload Identity grants the service accounts that these names give."
  type = object({
    namespace = optional(string, "levelplane")
    release   = optional(string, "levelplane")
  })
  default = {}
}

variable "chart_values" {
  description = "Give the chart's values, the manifests and the controllers' values (outputs.tf). False: the module makes the GCP resources only, and what runs in the cluster is yours to configure; sign_in, first_workspace and levelplane's URLs aren't needed then."
  type        = bool
  default     = true
}

variable "levelplane" {
  description = <<-EOT
    The values that Levelplane gives you for a byoc install. control_plane_member and
    data_plane_id are optional. When you set them, the module makes the link key in your
    project, and only that member can sign with it. Give Levelplane the link_key output.
  EOT
  type = object({
    control_plane_url    = optional(string)
    relay_url            = optional(string)
    control_plane_member = optional(string)
    data_plane_id        = optional(string)
  })
  default = {}

  validation {
    condition     = var.mode != "byoc" || !var.chart_values || (var.levelplane.control_plane_url != null && var.levelplane.relay_url != null)
    error_message = "A byoc install needs levelplane.control_plane_url and levelplane.relay_url."
  }
  validation {
    condition     = var.levelplane.control_plane_member == null || can(regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", coalesce(var.levelplane.data_plane_id, "-")))
    error_message = "The link key is named for your data plane: with levelplane.control_plane_member, give levelplane.data_plane_id, a UUID."
  }
}

variable "network" {
  description = <<-EOT
    The VPC. With create = true, the module makes a VPC with a subnet for the cluster's
    nodes (with secondary ranges for its pods and services), private services access for the
    database, and, except in air-gapped installs, Cloud NAT. proxy_only adds a subnet for
    regional application load balancers. With create = false, give network_id,
    subnetwork_id and the names of the subnet's pods and services ranges; the network needs
    private services access for a database the module makes.
  EOT
  type = object({
    create = optional(bool, true)
    cidrs = optional(object({
      nodes            = optional(string, "10.0.0.0/20")
      pods             = optional(string, "10.4.0.0/14")
      services         = optional(string, "10.1.0.0/20")
      private_services = optional(string, "10.2.0.0/20")
      proxy_only       = optional(string)
    }), {})
    network_id          = optional(string)
    subnetwork_id       = optional(string)
    pods_range_name     = optional(string)
    services_range_name = optional(string)
  })
  default = {}

  validation {
    condition     = var.network.create || (var.network.network_id != null && var.network.subnetwork_id != null && var.network.pods_range_name != null && var.network.services_range_name != null)
    error_message = "With network.create = false, give network.network_id, network.subnetwork_id, network.pods_range_name and network.services_range_name."
  }
}

variable "cluster" {
  description = <<-EOT
    The GKE cluster. With create = true, the module makes an Autopilot cluster with private
    nodes, whose agent sandboxes run in GKE Sandbox (gVisor). Its control plane has no IP
    endpoint: kubectl and Terraform reach it through its DNS endpoint, where IAM decides who
    gets in, from anywhere, or only from the VPC with dns_endpoint_external = false (the
    default in air-gapped installs). With create = false, give the name and location of your
    cluster. It must run Workload Identity and GKE Sandbox (Autopilot does both).
  EOT
  type = object({
    create                = optional(bool, true)
    name                  = optional(string) # default: var.name
    location              = optional(string) # default: var.region
    release_channel       = optional(string, "REGULAR")
    deletion_protection   = optional(bool, true)
    dns_endpoint_external = optional(bool)
    maintenance_window = optional(object({
      start_time = string
      end_time   = string
      recurrence = string
    }))
  })
  default = {}

  validation {
    condition     = var.mode != "air-gapped" || var.cluster.dns_endpoint_external != true
    error_message = "An air-gapped cluster is reached from its VPC only: leave cluster.dns_endpoint_external unset."
  }
}

variable "database" {
  description = <<-EOT
    Postgres. With create = true, the module makes a Cloud SQL instance with a private IP
    only, TLS required, and a user and a database for each app, and a user for Temporal,
    which makes its own databases. Their passwords are in Secret Manager, never in
    Terraform's state: raise password_version to change them all. temporal = false: no
    Temporal user, for a Temporal of yours (the chart's dataPlane.temporal). With
    create = false, give host, and fill the database secrets yourself.
  EOT
  type = object({
    create                      = optional(bool, true)
    host                        = optional(string)
    tier                        = optional(string, "db-custom-2-7680")
    availability_type           = optional(string, "ZONAL")
    disk_size_gb                = optional(number, 20)
    backup_retention_days       = optional(number, 7)
    point_in_time_recovery_days = optional(number, 7)
    deletion_protection         = optional(bool, true)
    password_version            = optional(number, 1)
    temporal                    = optional(bool, true)
  })
  default = {}

  validation {
    condition     = var.database.create || var.database.host != null
    error_message = "With database.create = false, give database.host."
  }
}

variable "files" {
  description = <<-EOT
    The buckets. Cloud Storage encrypts each file with its workspace's key in Cloud KMS.
    With create = true, the module makes a private bucket named bucket, or
    <name>-files-<random>; a deleted file can be restored for soft_delete_days (0, or 7 to
    90). With create = false, give the name of your bucket. In self-hosted and air-gapped
    installs, the relay keeps its file chunks in a bucket of its own: relay_bucket, or
    <name>-relay-<random>. The buckets' IAM policies are the module's: admins manage them
    without reading files (default: whoever runs Terraform), viewers read their settings.
  EOT
  type = object({
    create           = optional(bool, true)
    bucket           = optional(string)
    soft_delete_days = optional(number, 7)
    force_destroy    = optional(bool, false)
    relay_bucket     = optional(string)
    admins           = optional(map(string))
    viewers          = optional(map(string), {})
  })
  default = {}

  validation {
    condition     = var.files.create || var.files.bucket != null
    error_message = "With files.create = false, give files.bucket."
  }
}

variable "ingress" {
  description = <<-EOT
    The hostnames people and other systems use, on a static regional address served by
    Traefik. web_hostname is the web app. control_plane_hostname is where people sign in,
    and self-hosted and air-gapped installs need it. exchange_relay_hostname is where other
    installs reach this one's Exchange relay, and public_api_hostname is the public API.
    Both are optional. cert-manager gets each hostname's certificate from Let's Encrypt, or
    from cluster_issuer, a ClusterIssuer of yours; air-gapped installs, with no issuer, use
    TLS Secrets you create. Give dns_zone, a Cloud DNS zone in the project, to point the
    hostnames at the address there. The address is internal in air-gapped installs.
    Null: no Ingress.
  EOT
  type = object({
    web_hostname            = string
    control_plane_hostname  = optional(string)
    exchange_relay_hostname = optional(string)
    public_api_hostname     = optional(string)
    cluster_issuer          = optional(string)
    dns_zone                = optional(string)
  })
  default = null

  validation {
    condition     = var.mode == "byoc" || !var.chart_values || try(var.ingress.control_plane_hostname, null) != null
    error_message = "self-hosted and air-gapped installs sign people in here: set ingress.control_plane_hostname."
  }
}

variable "vertex_ai" {
  description = "Claude on Vertex AI for the agent and costing, in your project, at location (us, eu, or global). models are the chart's model aliases. Enable the models in Vertex AI's Model Garden first. Null: Anthropic's API instead, with secrets.anthropic_api_key. Air-gapped installs have no models and ignore this variable."
  type = object({
    location = optional(string, "us")
    models = optional(object({
      fast     = optional(string, "anthropic:claude-haiku-5-5")
      standard = optional(string, "anthropic:claude-sonnet-5-5")
    }), {})
  })
  default = {}
}

variable "costing_worker" {
  description = "Gives the costing worker (the chart's costingWorker.enabled) its own Google service account: the files and Vertex AI."
  type        = bool
  default     = false
}

variable "exchange_signing" {
  description = "A key ring for the data plane's Exchange signing keys, which the worker alone makes and uses. False: none, and the data plane can't sign Exchange messages."
  type        = bool
  default     = true
}

variable "control_plane_signing" {
  description = "In self-hosted and air-gapped installs: the control plane signs people's tokens with keys in Cloud KMS, in a key ring of its own, as its own Kubernetes service account (service_account, default <release>-control-plane-signing), which cluster_manifests makes. Null: it keeps its signing keys in its database."
  type = object({
    service_account = optional(string)
  })
  default = null
}

variable "email" {
  description = "Email through your SMTP server. Give its password in secrets.smtp_password. Null: no email."
  type = object({
    host         = string
    port         = optional(number, 587)
    security     = optional(string, "starttls")
    username     = string
    from_address = string
  })
  default = null
}

variable "clamav_mirror" {
  description = "Every install checks uploads for viruses with ClamAV, whose signatures come from ClamAV's CDN. An air-gapped install can't reach it: give a mirror of your own (https), or the signatures stay those of the chart's image until its next release."
  type        = string
  default     = null

  validation {
    condition     = var.clamav_mirror == null || startswith(coalesce(var.clamav_mirror, "-"), "https://")
    error_message = "clamav_mirror starts with https://."
  }
}

variable "image_registry" {
  description = "The registry that holds a copy of every image, for the chart's global.imageRegistry and the controllers. Air-gapped installs need it: grant the node_service_account output read access to it. Null: the images' public registries."
  type        = string
  default     = null

  validation {
    condition     = var.mode != "air-gapped" || var.image_registry != null
    error_message = "An air-gapped install pulls every image from image_registry: set it."
  }
}

variable "sign_in" {
  description = "Your OIDC provider, which signs people in to a self-hosted or air-gapped install: its issuer URL and the client ID it gave Levelplane. Give the client's secret in secrets.oidc_client_secret."
  type = object({
    issuer    = string
    client_id = string
  })
  default = null

  validation {
    condition     = var.mode == "byoc" || !var.chart_values || var.sign_in != null
    error_message = "self-hosted and air-gapped installs sign people in with your OIDC provider: set sign_in."
  }
}

variable "first_workspace" {
  description = "The workspace a self-hosted or air-gapped install makes when it first starts. People whose email is in domains sign in to it, and admins get an invitation. Made once: change it later in the app."
  type = object({
    name    = string
    slug    = string
    domains = list(string)
    admins  = list(string)
  })
  default = null

  validation {
    condition     = var.mode == "byoc" || !var.chart_values || var.first_workspace != null
    error_message = "self-hosted and air-gapped installs make their first workspace: set first_workspace."
  }
}

variable "secrets" {
  description = <<-EOT
    The secrets you give. enrollment_code is Levelplane's, for a byoc install.
    oidc_client_secret is your OIDC client's, for a self-hosted or air-gapped install.
    anthropic_api_key is needed with vertex_ai = null. smtp_password is your SMTP server's.
    otlp_username and otlp_password (telemetry.otlp_auth = "basic") or otlp_token ("bearer")
    are your OTLP endpoint's. Ephemeral: Terraform writes them to Secret Manager and keeps
    none. It writes them on the first apply, and again each time you raise secrets_version,
    so give all of them then. Unused with generate_secrets = false.
  EOT
  type = object({
    enrollment_code    = optional(string)
    oidc_client_secret = optional(string)
    anthropic_api_key  = optional(string)
    smtp_password      = optional(string)
    otlp_username      = optional(string)
    otlp_password      = optional(string)
    otlp_token         = optional(string)
  })
  default   = {}
  ephemeral = true
}

variable "telemetry" {
  description = <<-EOT
    Where the install's monitoring goes: the pods' logs, the cluster's metrics, and the
    apps' traces, metrics and logs. Empty: a Grafana stack in the cluster (Loki, Tempo,
    Mimir, on buckets of their own), which admins open at https://<web_hostname>/grafana.
    With otlp_endpoint: there, over OTLP/HTTP, and nothing is stored here. otlp_auth is
    none, basic (secrets.otlp_username and otlp_password) or bearer (secrets.otlp_token).
    retention_days is how long the bundled stack keeps data. enabled = false installs no
    monitoring at all.
  EOT
  type = object({
    enabled        = optional(bool, true)
    otlp_endpoint  = optional(string)
    otlp_auth      = optional(string, "none")
    retention_days = optional(number, 30)
  })
  default = {}

  validation {
    condition     = var.telemetry.enabled || var.telemetry.otlp_endpoint == null
    error_message = "telemetry.otlp_endpoint sends monitoring somewhere: leave telemetry.enabled on."
  }
  validation {
    condition     = contains(["none", "basic", "bearer"], var.telemetry.otlp_auth)
    error_message = "telemetry.otlp_auth is none, basic or bearer."
  }
  validation {
    condition     = var.telemetry.otlp_endpoint == null || can(regex("^https?://", var.telemetry.otlp_endpoint))
    error_message = "telemetry.otlp_endpoint is a URL: https://..."
  }
  validation {
    condition     = var.telemetry.otlp_endpoint != null || var.telemetry.otlp_auth == "none"
    error_message = "telemetry.otlp_auth is for an otlp_endpoint: set one."
  }
}

variable "secrets_version" {
  description = "Raise it to write var.secrets again, such as a new enrollment code."
  type        = number
  default     = 1
}

variable "generate_secrets" {
  description = "Generate the random secrets the chart needs, once, in Secret Manager, and write var.secrets beside them. False: Terraform writes no secret's value; you fill the secrets (what var.secrets would hold goes in <name>-dp-app and <name>-cp-app), and give sandbox_token_sha256."
  type        = bool
  default     = true
}

variable "sandbox_token_sha256" {
  description = "With generate_secrets = false: the SHA-256 of the sandbox-token in <name>-dp-app, for the chart's sandbox.auth.tokenSha256. Null: set that value in your own chart values."
  type        = string
  default     = null

  validation {
    condition     = var.sandbox_token_sha256 == null || can(regex("^[0-9a-f]{64}$", var.sandbox_token_sha256))
    error_message = "sandbox_token_sha256 is 64 lowercase hex characters."
  }
}
