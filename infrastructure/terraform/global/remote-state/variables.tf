variable "region" {
  description = "AWS region for the state bucket + lock table."
  type        = string
  default     = "us-east-1"
}

variable "state_bucket_name" {
  description = "Globally-unique S3 bucket name for Terraform remote state."
  type        = string
  default     = "karchistrate-terraform-state"
}

variable "lock_table_name" {
  description = "DynamoDB table name for Terraform state locking."
  type        = string
  default     = "karchistrate-terraform-locks"
}

variable "tags" {
  description = "Tags applied to the state resources."
  type        = map(string)
  default = {
    Project   = "karchistrate"
    ManagedBy = "terraform"
    Component = "remote-state"
  }
}
