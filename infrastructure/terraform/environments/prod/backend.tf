# Remote state. The bucket and the region depend on the installation, so scripts/aws/up.sh and down.sh pass them:
#   terraform init -backend-config=bucket=<namePrefix>-terraform-state -backend-config=region=<aws.region>
# `terraform init -backend=false` is enough for `terraform validate`.
terraform {
  backend "s3" {
    key          = "environments/prod/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
  }
}
