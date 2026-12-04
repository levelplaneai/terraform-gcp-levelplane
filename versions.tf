terraform {
  # Write-only arguments (password_wo, secret_data_wo) and ephemeral passwords: no database
  # password reaches the state or a plan.
  required_version = ">= 1.11"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 7.0"
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.7"
    }
  }
}
