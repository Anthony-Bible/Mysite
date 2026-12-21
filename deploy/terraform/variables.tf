variable "project_id" {
  description = "GCP project ID"
  type        = string
  default     = "gen-lang-client-0479899208"
}

variable "region" {
  description = "GCP region"
  type        = string
  default     = "us-central1"
}

variable "instance_name" {
  description = "Existing Cloud SQL instance for the forum database. Owned by sre-bible's Terraform; read-only here."
  type        = string
  default     = "sre-bible"
}

variable "k8s_namespace" {
  description = "Kubernetes namespace of mystaticsite-deployment"
  type        = string
  default     = "default"
}

variable "k8s_service_account" {
  description = "Kubernetes service account mystaticsite-deployment runs as (k8s/mysite.serviceaccount.yaml)"
  type        = string
  default     = "mysite"
}
