# Installs Levelplane in the cluster that the root module made or was given, from its
# outputs: cert-manager, External Secrets and Traefik, the manifests (the namespace, the
# secret store and its ExternalSecrets, the Let's Encrypt issuer), monitoring, and the
# levelplane chart, in that order. The hostnames already point at Traefik's address, which
# the root module made.
#
# Everything is a Helm release, so a plan needs no CRD in the cluster yet, and an upgrade is
# a new module version. Customers who deploy with Argo CD or Flux skip this module and use
# the root module's outputs.

locals {
  install = var.levelplane.install

  levelplane_repository = coalesce(var.chart_registry, "oci://ghcr.io/levelplaneai/charts")
  # Known at plan, unlike Traefik's values, which carry an address made in the same apply.
  ingress = local.install.ingress
}

# First: its webhook checks the issuer the manifests make, and its CRDs must be there.
resource "helm_release" "cert_manager" {
  count = local.ingress ? 1 : 0

  replace          = true # see the levelplane release
  name             = "cert-manager"
  namespace        = "cert-manager"
  create_namespace = true
  repository       = coalesce(var.chart_registry, local.install.controllers.cert_manager.repository)
  chart            = local.install.controllers.cert_manager.chart
  version          = local.install.controllers.cert_manager.version
  values           = [local.install.cert_manager]
  wait             = true
}

resource "helm_release" "external_secrets" {
  replace          = true # see the levelplane release
  name             = "external-secrets"
  namespace        = "external-secrets"
  create_namespace = true
  repository       = coalesce(var.chart_registry, local.install.controllers.external_secrets.repository)
  chart            = local.install.controllers.external_secrets.chart
  version          = local.install.controllers.external_secrets.version
  values           = [local.install.external_secrets]
  # Its webhook checks the secret store and the ExternalSecrets the manifests create.
  wait = true
}

resource "helm_release" "traefik" {
  count = local.ingress ? 1 : 0

  replace          = true # see the levelplane release
  name             = "traefik"
  namespace        = "traefik"
  create_namespace = true
  repository       = coalesce(var.chart_registry, local.install.controllers.traefik.repository)
  chart            = local.install.controllers.traefik.chart
  version          = local.install.controllers.traefik.version
  values           = [local.install.traefik]
  wait             = true
}

resource "helm_release" "manifests" {
  replace   = true # see the levelplane release
  name      = "${local.install.release}-gcp"
  namespace = "kube-system" # the namespace it makes isn't there yet
  chart     = "${path.module}/charts/manifests"
  values    = [yamlencode({ manifests = local.install.manifests })]
  wait      = true
  timeout   = 900

  depends_on = [helm_release.external_secrets, helm_release.cert_manager]
}

# Monitoring (docs/specs/v3-install-monitoring.md): Alloy, and without an OTLP endpoint of
# yours, Loki, Tempo, Mimir and Grafana, in the monitoring namespace the manifests make.
resource "helm_release" "monitoring" {
  for_each = local.install.monitoring

  replace    = true # see the levelplane release
  name       = each.key
  namespace  = "monitoring"
  repository = coalesce(var.chart_registry, each.value.repository)
  chart      = each.value.chart
  version    = each.value.version
  values     = [each.value.values]
  wait       = true
  timeout    = 900

  depends_on = [helm_release.manifests]
}

resource "helm_release" "levelplane" {
  # A failed install stays, to look into (helm status, kubectl), and the next apply
  # installs it again: replace re-uses the name of a failed release, never of one that
  # runs.
  replace    = true
  name       = local.install.release
  namespace  = local.install.namespace
  repository = local.levelplane_repository
  chart      = "levelplane"
  version    = coalesce(var.chart_version, local.module_version)
  values     = concat([local.install.helm_values], var.values)
  # Its pods, migrations first: a first install takes a few minutes.
  wait    = true
  timeout = 1200

  depends_on = [helm_release.manifests, helm_release.traefik]
}
