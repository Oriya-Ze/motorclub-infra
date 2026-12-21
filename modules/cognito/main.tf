locals {
  name_prefix         = "${var.project_name}-${var.environment}"
  enable_google_oauth = var.google_client_id != "" && var.google_client_secret != ""
  enable_apple_oauth = alltrue([
    local.enable_google_oauth, var.apple_services_id != "", var.apple_team_id != "", var.apple_key_id != "", var.apple_private_key != ""
  ])
  oauth_providers = concat(
    ["COGNITO"],
    local.enable_google_oauth ? ["Google"] : [],
    local.enable_apple_oauth ? ["SignInWithApple"] : [],
  )
  oauth_callback_urls = distinct(concat(var.oauth_callback_urls, var.extra_oauth_callback_urls))
  oauth_logout_urls   = distinct(concat(var.oauth_logout_urls, var.extra_oauth_logout_urls))
  common_tags = merge(var.tags, {
    Project     = "MotorClub"
    Environment = var.environment
    ManagedBy   = "Terraform"
    Component   = "cognito"
  })
}

resource "aws_cognito_user_pool" "main" {
  lifecycle {
    prevent_destroy = true
  }

  name = "${local.name_prefix}-users"

  # AWS refuses to delete the pool while this is on, on top of Terraform's prevent_destroy.
  deletion_protection = "ACTIVE"

  username_attributes      = ["email"]
  auto_verified_attributes = ["email"]

  username_configuration {
    case_sensitive = false
  }

  password_policy {
    minimum_length    = 8
    require_lowercase = true
    require_numbers   = true
    require_symbols   = false
    require_uppercase = false
  }

  account_recovery_setting {
    recovery_mechanism {
      name     = "verified_email"
      priority = 1
    }
  }

  dynamic "email_configuration" {
    for_each = var.enable_ses_email && !var.enable_resend_email ? [1] : []
    content {
      email_sending_account = "DEVELOPER"
      source_arn            = aws_ses_domain_identity.main[0].arn
      from_email_address    = var.from_email_address
    }
  }

  dynamic "email_configuration" {
    for_each = var.enable_ses_email || var.enable_resend_email ? [] : [1]
    content {
      email_sending_account = "COGNITO_DEFAULT"
    }
  }

  dynamic "lambda_config" {
    for_each = var.enable_resend_email ? [1] : []
    content {
      custom_email_sender {
        lambda_arn     = aws_lambda_function.resend_email[0].arn
        lambda_version = "V1_0"
      }
      kms_key_id = aws_kms_key.cognito_email[0].arn
    }
  }

  verification_message_template {
    default_email_option = "CONFIRM_WITH_CODE"
  }

  schema {
    name                     = "email"
    attribute_data_type      = "String"
    required                 = true
    mutable                  = true
    developer_only_attribute = false

    string_attribute_constraints {
      min_length = 1
      max_length = 256
    }
  }

  schema {
    name                     = "name"
    attribute_data_type      = "String"
    required                 = false
    mutable                  = true
    developer_only_attribute = false

    string_attribute_constraints {
      min_length = 0
      max_length = 256
    }
  }

  schema {
    name                     = "preferred_username"
    attribute_data_type      = "String"
    required                 = false
    mutable                  = true
    developer_only_attribute = false

    string_attribute_constraints {
      min_length = 0
      max_length = 256
    }
  }

  # Kept for Cognito compatibility (schema attributes cannot be removed once added).
  schema {
    name                     = "phone_number"
    attribute_data_type      = "String"
    required                 = false
    mutable                  = true
    developer_only_attribute = false

    string_attribute_constraints {
      min_length = 0
      max_length = 20
    }
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-users"
  })
}

resource "aws_cognito_user_pool_domain" "main" {
  count        = local.enable_google_oauth ? 1 : 0
  domain       = var.cognito_domain_prefix != "" ? var.cognito_domain_prefix : local.name_prefix
  user_pool_id = aws_cognito_user_pool.main.id
}

resource "aws_cognito_identity_provider" "google" {
  count = local.enable_google_oauth ? 1 : 0

  user_pool_id  = aws_cognito_user_pool.main.id
  provider_name = "Google"
  provider_type = "Google"

  provider_details = {
    authorize_scopes = "email openid profile"
    client_id        = var.google_client_id
    client_secret    = var.google_client_secret
  }

  attribute_mapping = {
    email              = "email"
    email_verified     = "email_verified"
    name               = "name"
    preferred_username = "email"
    username           = "sub"
  }

  # Cognito fills in Google's own endpoints when the provider is created. They are not set here, so without this
  # every plan offers to remove them, and Cognito puts them back at once. The client id, secret and scopes above
  # stay managed by Terraform.
  lifecycle {
    ignore_changes = [
      provider_details["attributes_url"],
      provider_details["attributes_url_add_attributes"],
      provider_details["authorize_url"],
      provider_details["oidc_issuer"],
      provider_details["token_request_method"],
      provider_details["token_url"],
    ]
  }
}

# Apple gives the name only on a person's very first sign-in, and the site asks for it when it is missing.
resource "aws_cognito_identity_provider" "apple" {
  count = nonsensitive(local.enable_apple_oauth) ? 1 : 0

  user_pool_id  = aws_cognito_user_pool.main.id
  provider_name = "SignInWithApple"
  provider_type = "SignInWithApple"

  provider_details = {
    authorize_scopes = "email name"
    client_id        = var.apple_services_id
    team_id          = var.apple_team_id
    key_id           = var.apple_key_id
    private_key      = var.apple_private_key
  }

  attribute_mapping = {
    email          = "email"
    email_verified = "email_verified"
    name           = "name"
    username       = "sub"
  }

  # Cognito fills in Apple's own endpoints, as it does for Google above. It also never returns the private key, so
  # every plan would offer to add it again. To change anything in this resource (a new key, scopes, mapping), take
  # private_key out of this list for that apply: otherwise the update is sent to Cognito without a key.
  lifecycle {
    ignore_changes = [
      provider_details["private_key"],
      provider_details["attributes_url_add_attributes"],
      provider_details["authorize_url"],
      provider_details["oidc_issuer"],
      provider_details["token_request_method"],
      provider_details["token_url"],
    ]
  }
}

resource "aws_cognito_user_pool_client" "api" {
  name         = "${local.name_prefix}-api-client"
  user_pool_id = aws_cognito_user_pool.main.id

  generate_secret = true

  explicit_auth_flows = [
    "ALLOW_USER_PASSWORD_AUTH",
    "ALLOW_REFRESH_TOKEN_AUTH",
  ]

  prevent_user_existence_errors = "ENABLED"
  supported_identity_providers  = local.oauth_providers

  callback_urls = local.enable_google_oauth ? local.oauth_callback_urls : null
  logout_urls   = local.enable_google_oauth ? local.oauth_logout_urls : null

  allowed_oauth_flows_user_pool_client = local.enable_google_oauth
  allowed_oauth_flows                  = local.enable_google_oauth ? ["code"] : []
  allowed_oauth_scopes                 = local.enable_google_oauth ? ["openid", "email", "profile"] : []

  read_attributes = [
    "email",
    "name",
    "preferred_username",
  ]

  write_attributes = [
    "email",
    "name",
    "preferred_username",
  ]

  depends_on = [aws_cognito_identity_provider.google, aws_cognito_identity_provider.apple]
}
