# Install Levelplane on GCP

This module installs Levelplane in your GCP project. It creates the network, the GKE
Autopilot cluster, the Cloud SQL database, the buckets, the keys, and the secrets, or it uses
the ones you already have. Its `install` submodule can also install Levelplane in the
cluster.

Use the module version that matches the chart version. Module `0.4.0` installs chart
`0.4.0`.

## System requirements

These requirements are for a `byoc` install with the module's defaults. To use an existing
network, cluster, database, or bucket, see
[use your own infrastructure](#use-your-own-infrastructure).

### Tools and access

- Terraform 1.11 or later, with the `hashicorp/google` provider 7.0 or later.
- The gcloud CLI, with Application Default Credentials for an account that owns the
  project.
- The `iam.googleapis.com` and `cloudresourcemanager.googleapis.com` APIs, turned on before
  the first apply. Terraform turns on the other APIs: Cloud KMS, Compute Engine, GKE,
  Cloud Monitoring, Secret Manager, Cloud Storage, Service Networking, Cloud SQL Admin, and
  Vertex AI.
- An enrollment code, the control plane URL, and the Exchange relay URL, from Levelplane.

### GCP resources

| Resource | Default |
|---|---|
| VPC | A subnet of `10.0.0.0/20` for nodes, `10.4.0.0/14` for pods, `10.1.0.0/20` for services, and `10.2.0.0/20` for private services access. Cloud NAT for outbound traffic. |
| GKE | An Autopilot cluster on the `REGULAR` release channel. GKE Sandbox (gVisor) isolates the agent sandboxes. Autopilot sizes the nodes to the pods. |
| Database | Cloud SQL for PostgreSQL 18, `db-custom-2-7680` (2 vCPUs, 7.5 GB of memory), in one zone, with a 20 GB disk and 7 days of backups |
| Object storage | A Cloud Storage bucket for files, and one each for the monitoring stack's logs, metrics, and traces |
| Keys and secrets | Cloud KMS keys and Secret Manager secrets, in the install's region |
| Ingress | A static regional external IP address and a network load balancer. TLS ends in the cluster, at Traefik, with Let's Encrypt certificates. |
| Email | Your SMTP server. Optional. |

### Network

- People reach Levelplane over HTTPS (port 443) at the ingress address.
- Let's Encrypt checks each hostname over HTTP (port 80) at the ingress address. To keep
  port 80 closed, give a certificate issuer of your own in `ingress.cluster_issuer`.
- Connections to Levelplane are outbound only. Levelplane opens no connection into the VPC.
- The VPC needs outbound HTTPS to these hosts:
	- Levelplane's control plane and Exchange relay.
	- The image registries `ghcr.io`, `docker.io`, `quay.io`, and `registry.k8s.io`.
	- `database.clamav.net`, for virus signatures.
	- `acme-v02.api.letsencrypt.org`, for certificates.
	- The Google APIs, including Vertex AI.
- The machine that runs Terraform needs HTTPS to the cluster's DNS endpoint and to the
  chart repositories `ghcr.io`, `charts.jetstack.io`, `charts.external-secrets.io`,
  `traefik.github.io`, `grafana.github.io`, and `grafana-community.github.io`.

### DNS

- A hostname for the web app, such as `levelplane.example.com`.
- A Cloud DNS zone in the project lets Terraform create the records. With DNS elsewhere,
  you create the records in the `dns_records` output.

### Models

- Claude Haiku and Claude Sonnet, turned on in Vertex AI's Model Garden. They run in the
  `us` location by default. See [choose the agent's models](#optional-choose-the-agents-models).
- An Anthropic API key can replace Vertex AI.

### Other install types

- A `self-hosted` install also needs an OIDC client in your identity provider.
- An `air-gapped` install needs no internet access. It needs copies of the images and
  charts in your own registries, and TLS certificates of your own. Run Terraform from
  inside the VPC. See [before you start](#before-you-start).

## Choose what Terraform manages

| Terraform manages | Your configuration has | You install and upgrade Levelplane with |
|---|---|---|
| The GCP infrastructure and Levelplane | `module "levelplane"`, `provider "helm"`, and `module "levelplane_install"` | `terraform apply`. An upgrade is a new module `version`. |
| The GCP infrastructure only | `module "levelplane"` | Argo CD, Flux, or Helm, from the module's outputs. See [deploy Levelplane with your own tools](#deploy-levelplane-with-your-own-tools). |

Either way, follow [install](#install). For the GCP infrastructure only, leave out
`provider "helm"` and `module "levelplane_install"` in step 1.

To change your choice later:

- **From both to the infrastructure only:** Don't just delete `module "levelplane_install"`,
  because Terraform would uninstall Levelplane. Replace it with this block, and apply.
  Terraform forgets the Helm releases, and leaves them in place. Keep `provider "helm"`
  until that apply is done.

	```hcl
	removed {
		from = module.levelplane_install
		lifecycle {
			destroy = false
		}
	}
	```
- **From the infrastructure only to both:** Add the submodule, and an `import` block for
  each of the four charts you installed. Their IDs are `cert-manager/cert-manager`,
  `external-secrets/external-secrets`, `traefik/traefik`, and `levelplane/levelplane`. The
  submodule installs `cluster_manifests` as a Helm release too, so let Helm adopt what you
  applied with `kubectl`, and then apply:

	```sh
	terraform output -json levelplane | jq -r '.cluster_manifests' > manifests.yaml
	kubectl label -f manifests.yaml app.kubernetes.io/managed-by=Helm
	kubectl annotate -f manifests.yaml meta.helm.sh/release-name=levelplane-gcp \
		meta.helm.sh/release-namespace=kube-system
	```

## Pick an install type

Set `mode` to one of these install types.

| `mode` | What runs in your GCP project | What runs at Levelplane |
|---|---|---|
| `byoc` | The web app and the data plane, with all of your data, files, and keys | Sign-in (the control plane), the Exchange relay, and Costing Studio |
| `self-hosted` | Everything, including sign-in (the control plane) | Nothing |
| `air-gapped` | Everything, in a network with no internet access | Nothing |

The Exchange relay carries documents between the workspaces of different companies, such
as an RFQ from a customer to its supplier.

Costing Studio is where Levelplane's costing team builds and tests the costing catalog:
the processes, tools, and default rates that costing runs on. A `byoc` data plane gets
each new catalog release automatically, with no upgrade.

In a `byoc` install, this data crosses between your project and Levelplane's. Your
project opens every connection.

- At sign-in, and when your directory changes: each person's name, email address, and
  workspace memberships.
- Every minute: the data plane sends its health, the names of the models it uses, and the
  costing catalog release it runs. It gets its feature flags back.
- Levelplane's costing catalog: the processes, tools, and default rates that costing runs
  on. The data plane downloads each new release. It's Levelplane's own content, and none of
  your data goes the other way: your parts, drawings, and costings stay in your project.
- Through the Exchange relay: documents sent to and from other companies. They are
  encrypted, and the relay can't read them.

A `self-hosted` or `air-gapped` install sends nothing to Levelplane. Exchange with other
companies and costing aren't available in these installs yet: costing needs Levelplane's
costing catalog.

Every install also has these:

- **Virus scanning:** ClamAV checks each upload before it's stored. It updates its
  signatures from its own servers.
- **Monitoring:** Grafana Alloy collects the pods' logs, the cluster's metrics, and the
  apps' traces, metrics, and logs. By default the install keeps them in its own Grafana
  stack (Loki, Tempo, and Mimir, on Cloud Storage buckets in your project). People who may
  edit the workspace open it at `https://<web_hostname>/grafana`, signed in as they sign in
  to Levelplane. You can send everything to your own monitoring instead, or turn monitoring
  off. See [monitoring](#monitoring).

## Before you start

You need Terraform 1.11 or later, the gcloud CLI, and Application Default Credentials
(`gcloud auth application-default login`) for an account that owns the project. Turn on
the two APIs Terraform needs before it can turn on the others:

```sh
gcloud services enable iam.googleapis.com cloudresourcemanager.googleapis.com --project <project>
```

Get these ready for your install type:

- **byoc:** Ask Levelplane for the enrollment code, the control plane URL, and the
  Exchange relay URL.
- **self-hosted and air-gapped:** Create an OIDC client for Levelplane in your identity
  provider, with the redirect URI `https://<control_plane_hostname>/v1/auth/callback`. Note
  its issuer URL, client ID, and client secret.
- **air-gapped:** Copy every image to your registry, such as Artifact Registry, and keep
  each image's repository path. The chart's release notes list the chart's images. The
  `images` output lists the others. Grant the `node_service_account` output read access to
  the registry. Copy the `levelplane`, `external-secrets`, `traefik`, `cert-manager` and
  monitoring charts to an OCI registry. ClamAV can't reach its servers: set
  `clamav_mirror` to a signature mirror of your own. Without one, ClamAV uses the
  signatures in its image, which get older until you upgrade.

### Optional: choose the agent's models

By default the agent uses Claude on Vertex AI, in your project. If you keep Vertex AI,
enable Claude Haiku and Claude Sonnet in Vertex AI's Model Garden first. Set
`vertex_ai.location` to `eu` or `global` to run them elsewhere than the US.

To use Anthropic's API instead, set `vertex_ai = null`, and give your API key in
`secrets.anthropic_api_key`. An `air-gapped` install has no models.

### Optional: keep the link key in your project (byoc)

Levelplane's control plane signs the tokens that your data plane accepts when someone
signs in. It signs them with your data plane's link key.

- If you don't set `levelplane.control_plane_member`, the link key stays in Levelplane's
  key service. Sign-in works the same.
- If you set it, with `levelplane.data_plane_id`, the module creates the link key in Cloud
  KMS in your project. Levelplane gives you both values: the member is its control plane's
  identity. Every signature shows in your Cloud KMS audit logs, which the module turns on.
  To stop Levelplane from signing, disable the key's versions. Nobody can sign in until you
  enable them again.

The member gets a custom role on that key alone, `levelplaneLink_<name>`, with these
permissions and nothing else: it lists the key's versions, reads their public keys, signs
with them, and adds a version when the key is due to rotate.

```
cloudkms.cryptoKeyVersions.create
cloudkms.cryptoKeyVersions.list
cloudkms.cryptoKeyVersions.useToSign
cloudkms.cryptoKeyVersions.viewPublicKey
```

After `terraform apply`, give Levelplane the `link_key` output.

## Install

1. Add the module to your Terraform configuration. This example is a `byoc` install, with
   Terraform managing the GCP infrastructure and Levelplane:

	```hcl
	module "levelplane" {
		source  = "levelplaneai/levelplane/gcp"
		version = "0.4.0"

		project_id = "acme-levelplane"
		region     = "us-central1"

		mode = "byoc"
		levelplane = {
			control_plane_url = "https://..." # from Levelplane
			relay_url         = "https://..." # from Levelplane
		}
		secrets = { enrollment_code = var.enrollment_code }

		ingress = {
			web_hostname = "levelplane.example.com"
			dns_zone     = "example-com" # a Cloud DNS zone in the project
		}
	}

	provider "helm" {
		kubernetes = module.levelplane.kubernetes
	}

	module "levelplane_install" {
		source  = "levelplaneai/levelplane/gcp//modules/install"
		version = "0.4.0"

		levelplane = module.levelplane
	}

	variable "enrollment_code" {
		type      = string
		ephemeral = true
		default   = null
	}
	```

	For a `self-hosted` install, replace `mode`, `levelplane`, `secrets`, and `ingress`
	with these lines. Declare `oidc_client_secret` as you declared `enrollment_code`.

	```hcl
	mode = "self-hosted"
	sign_in = {
		issuer    = "https://sso.example.com/realms/levelplane"
		client_id = "levelplane"
	}
	first_workspace = {
		name    = "Acme"
		slug    = "acme"
		domains = ["acme.com"]     # people from these domains sign in to it
		admins  = ["ana@acme.com"] # each gets an invitation
	}
	secrets = { oidc_client_secret = var.oidc_client_secret }
	ingress = {
		web_hostname           = "levelplane.example.com"
		control_plane_hostname = "sign-in.levelplane.example.com"
		dns_zone               = "example-com"
	}
	```

	For an `air-gapped` install, start from the `self-hosted` lines. Set `mode` to
	`"air-gapped"`, and add this line to `module "levelplane"`:

	```hcl
	image_registry = "us-central1-docker.pkg.dev/acme-levelplane/images"
	```

	Then add `chart_registry` to `module "levelplane_install"`, and let Helm sign in to
	the registry:

	```hcl
	chart_registry = "oci://us-central1-docker.pkg.dev/acme-levelplane/charts"
	```

	```hcl
	data "google_client_config" "this" {}

	provider "helm" {
		kubernetes = module.levelplane.kubernetes
		registries = [{
			url      = "oci://us-central1-docker.pkg.dev"
			username = "oauth2accesstoken"
			password = data.google_client_config.this.access_token
		}]
	}
	```

	An `air-gapped` cluster's API is reached from its VPC only, so run Terraform from inside
	the VPC. Without an issuer of your own (`ingress.cluster_issuer`), create the TLS
	Secrets `levelplane-tls` (and `levelplane-public-api-tls` for the public API) in the
	`levelplane` namespace.

	If Terraform manages the GCP infrastructure only, leave out `provider "helm"` and
	`module "levelplane_install"`. After step 2, go to
	[deploy Levelplane with your own tools](#deploy-levelplane-with-your-own-tools).

	To use your own network, cluster, database, or bucket, see
	[use your own infrastructure](#use-your-own-infrastructure). To add chart values, set
	`values = [file("values.yaml")]` on the submodule. The Inputs tab of each module in the
	Terraform Registry lists every variable and its default.

2. Apply. It takes about 30 minutes.

	```sh
	terraform apply -var enrollment_code=lpe_...
	```

	For a `self-hosted` or `air-gapped` install, pass `-var oidc_client_secret=...`
	instead.

	If the apply fails while it installs a chart, the release stays in the cluster for you
	to look at, with `helm list -A` and `kubectl -n levelplane get pods`. Fix the cause,
	and apply again.

3. If your DNS isn't in Cloud DNS, create the records that the `dns_records` output lists.
   They point each hostname at the `ingress_ip` address. cert-manager gets each
   hostname's certificate once its record resolves.

4. For a `byoc` install with `control_plane_member`, give Levelplane the `link_key` output.

## Upgrade

Raise `version` on both modules to the new release, and apply. The submodule upgrades the
chart, and migrations run before the new version starts. If you deploy Levelplane with
your own tools, see [deploy Levelplane with your own tools](#deploy-levelplane-with-your-own-tools).

## Deploy Levelplane with your own tools

When Terraform manages the GCP infrastructure only, deploy these outputs of
`module "levelplane"` with Argo CD, Flux, or Helm, in this order:

1. The cert-manager chart, in the `cert-manager` namespace, with `cert_manager_values`.
2. The External Secrets chart, in the `external-secrets` namespace, with
   `external_secrets_values`.
3. `cluster_manifests`: the namespace, the secret store with its ExternalSecrets, and the
   Let's Encrypt issuer.
4. The Traefik chart, in the `traefik` namespace, with `traefik_values`.
5. The `levelplane` chart, in the `levelplane` namespace, with `helm_values` and your own
   values.

For example, with Helm and `kubectl`, after an `output "levelplane"` that holds
`module.levelplane`:

```sh
gcloud container clusters get-credentials levelplane --location us-central1 --dns-endpoint
for v in cert_manager_values external_secrets_values traefik_values helm_values; do
	terraform output -json levelplane | jq -r ".$v" > "$v.yaml"
done
helm install cert-manager cert-manager --repo https://charts.jetstack.io --version v1.21.3 \
	-n cert-manager --create-namespace -f cert_manager_values.yaml --wait
helm install external-secrets external-secrets --repo https://charts.external-secrets.io \
	-n external-secrets --create-namespace -f external_secrets_values.yaml --wait
terraform output -json levelplane | jq -r '.cluster_manifests' | kubectl apply -f -
helm install traefik traefik --repo https://traefik.github.io/charts \
	-n traefik --create-namespace -f traefik_values.yaml --wait
helm install levelplane oci://ghcr.io/levelplaneai/charts/levelplane --version 0.4.0 \
	-n levelplane -f helm_values.yaml
```

To upgrade, apply the new module version first, for the GCP changes that the release needs.
Then upgrade the chart with the new `helm_values`.

## Use your own infrastructure

Set `create = false` on a piece, and give the module what it needs instead:

- **Network:** Set `network.network_id`, `network.subnetwork_id`, and the names of the
  subnet's secondary ranges for pods and services (`pods_range_name`,
  `services_range_name`). Turn on Private Google Access on the subnet. A `byoc` or
  `self-hosted` install needs outbound internet access, such as Cloud NAT. For a database
  the module makes, the network needs private services access.
- **Cluster:** Set `cluster.name`, and `cluster.location` if it isn't the region. The
  cluster must run Workload Identity and GKE Sandbox, which Autopilot does, and enforce
  NetworkPolicies. The chart's NetworkPolicies keep agent sandboxes off the network.
- **Database:** Set `database.host`, which must run PostgreSQL 18. Put each app's URL, on
  its own, in `levelplane-dp-db` (and `levelplane-cp-db`). Use the form
  `postgresql+asyncpg://<user>:<password>@<host>:5432/<database>?ssl=require`. Put the
  password of a `temporal` user that can create databases in `levelplane-temporal-db` as
  `{"password": "..."}`. As a user that can create roles, create the role that the data
  plane's searches run as:

	```sql
	CREATE ROLE levelplane_search NOLOGIN;
	GRANT levelplane_search TO <data plane user> WITH INHERIT FALSE, SET TRUE;
	```
- **Bucket:** Set `files.bucket` to a private bucket in the region, with uniform
  bucket-level access. The module grants the apps `roles/storage.objectUser` on it, and
  leaves the rest of its policy to you.

## Secrets

Terraform keeps the secrets in Secret Manager, named `levelplane-...` (your `name`), and
stored in your region only.

- **Random keys:** Terraform generates them on the first apply and never writes them
  again. They never appear in Terraform's state or plans, except the sandbox token. The
  chart needs the token's SHA-256 on every apply, so the token is in the state. It only
  lets the worker run code in an agent sandbox.
- **Database passwords:** Terraform generates them, and they never appear in its state or
  plans.
- **Values you give:** Terraform writes `secrets` on the first apply and doesn't keep
  them. To change one, raise `secrets_version`, and give all of them again.

To fill every secret yourself, set `generate_secrets = false` and give
`sandbox_token_sha256`. Terraform then writes no secret's value: put what `secrets` would
hold in `levelplane-dp-app` (and `levelplane-cp-app`).

## Monitoring

By default, the install keeps 30 days of logs, metrics, and traces. Set
`telemetry.retention_days` to change that. The stack needs about 4 GB of memory. On
Autopilot, the pods' logs come through the Kubernetes API, and Google keeps the nodes'
metrics.

To send it all to your own monitoring over OTLP instead, give your endpoint and how it
signs in. The install then stores nothing:

```hcl
telemetry = {
	otlp_endpoint = "https://otlp-gateway-prod-us-east-0.grafana.net/otlp"
	otlp_auth     = "basic" # or "bearer", or "none"
}
secrets = {
	otlp_username = var.otlp_username # with "bearer": otlp_token
	otlp_password = var.otlp_password
}
```

To install no monitoring at all, set `telemetry = { enabled = false }`. The apps then export
nothing, and only `kubectl logs` and Cloud Logging show what they do.

## Change passwords and keys

- **Database passwords:** Raise `database.password_version`, and apply. Terraform sets the
  new passwords and writes them to Secret Manager. External Secrets gives the apps the new
  passwords within a minute.
- **Random keys:** Add a new version to the secret in Secret Manager. A new `session-key`
  signs everyone out. For Temporal, add a key next to the old one, and remove the old one
  only after every workflow that used it has finished.
- **Link key (byoc):** Levelplane's control plane adds a version when the key is due to
  rotate. To withdraw a version, disable it in Cloud KMS.
