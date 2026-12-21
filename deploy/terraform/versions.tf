terraform {
  required_version = ">= 1.9"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.4"
    }
  }

  # Same bucket as sre-bible's and password-exchange's Terraform, own prefix.
  backend "gcs" {
    bucket = "gen-lang-client-0479899208-tfstate"
    prefix = "mysite"
  }
}

provider "google" {
  project = var.project_id
  region  = var.region
}
