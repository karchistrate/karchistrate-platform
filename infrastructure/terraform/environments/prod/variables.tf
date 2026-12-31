variable "settings_file" {
  description = "Absolute path of the installation's settings file (docs/adr/0013). Default: infrastructure/environments/prod/settings.yaml, whose AWS account is a placeholder. scripts/aws/up.sh passes SETTINGS_FILE."
  type        = string
  default     = null
}

variable "products" {
  description = "The products that get deployed, with everything they need. `opensearch` and `spark` each add their node group. scripts/aws/up.sh takes them from applicationSets.products in the settings file."
  type        = list(string)
  default     = []
}
