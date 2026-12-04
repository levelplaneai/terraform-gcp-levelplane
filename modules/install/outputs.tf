output "chart_version" {
  description = "The levelplane chart's version that runs."
  value       = helm_release.levelplane.version
}
