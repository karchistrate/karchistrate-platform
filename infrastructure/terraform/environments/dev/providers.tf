provider "aws" {
  region = local.region
  # Never another account than the one in the settings.
  allowed_account_ids = [local.settings.aws.accountId]

  default_tags {
    tags = local.tags
  }
}
