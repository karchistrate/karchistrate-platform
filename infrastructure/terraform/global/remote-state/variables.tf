variable "account_id" {
  description = "The AWS account of the installation. Any other account is an error."
  type        = string
}

variable "region" {
  description = "AWS region of the state bucket."
  type        = string
}

variable "state_bucket_name" {
  description = "Globally unique S3 bucket name for Terraform remote state: <namePrefix>-terraform-state."
  type        = string
}

variable "tags" {
  description = "Tags applied to the state bucket."
  type        = map(string)
  default = {
    Project   = "karchistrate"
    ManagedBy = "terraform"
    Component = "remote-state"
  }
}
