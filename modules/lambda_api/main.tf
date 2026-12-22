data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

data "aws_caller_identity" "current" {}

data "aws_iam_policy_document" "lambda_rekognition" {
  statement {
    sid       = "DetectModerationLabels"
    effect    = "Allow"
    actions   = ["rekognition:DetectModerationLabels"]
    resources = ["*"]
  }
}

# Named after the role because it was first created by hand under that name and then imported.
resource "aws_iam_role_policy" "lambda_rekognition" {
  name   = "${aws_iam_role.lambda.name}-rekognition"
  role   = aws_iam_role.lambda.id
  policy = data.aws_iam_policy_document.lambda_rekognition.json
}

data "aws_iam_policy_document" "lambda_media_invalidation" {
  count = var.media_distribution_id != "" ? 1 : 0

  statement {
    sid       = "InvalidateRemovedMedia"
    effect    = "Allow"
    actions   = ["cloudfront:CreateInvalidation"]
    resources = ["arn:aws:cloudfront::${data.aws_caller_identity.current.account_id}:distribution/${var.media_distribution_id}"]
  }
}

resource "aws_iam_role_policy" "lambda_media_invalidation" {
  count = var.media_distribution_id != "" ? 1 : 0

  name   = "${local.name_prefix}-api-lambda-media-invalidation"
  role   = aws_iam_role.lambda.id
  policy = data.aws_iam_policy_document.lambda_media_invalidation[0].json
}

data "aws_iam_policy_document" "lambda_s3_media" {
  statement {
    sid    = "MediaObjectAccess"
    effect = "Allow"
    actions = [
      "s3:PutObject",
      "s3:GetObject",
      "s3:DeleteObject",
      "s3:AbortMultipartUpload",
    ]
    resources = [
      "arn:aws:s3:::${var.media_bucket_name}/users/*",
      "arn:aws:s3:::${var.media_bucket_name}/processed/*",
    ]
  }
}

data "aws_iam_policy_document" "lambda_cognito" {
  count = var.auth_provider == "cognito" ? 1 : 0

  statement {
    sid    = "CognitoUserPoolAuth"
    effect = "Allow"
    actions = [
      "cognito-idp:SignUp",
      "cognito-idp:ConfirmSignUp",
      "cognito-idp:ResendConfirmationCode",
      "cognito-idp:InitiateAuth",
      "cognito-idp:ForgotPassword",
      "cognito-idp:ConfirmForgotPassword",
      "cognito-idp:ChangePassword",
      "cognito-idp:AdminGetUser",
      "cognito-idp:AdminCreateUser",
      "cognito-idp:AdminSetUserPassword",
      "cognito-idp:AdminDeleteUser",
      # Google sign-in: join a Google login to an existing password account, and find it when deleting an account.
      "cognito-idp:AdminLinkProviderForUser",
      "cognito-idp:ListUsers",
    ]
    resources = [var.cognito_user_pool_arn]
  }
}

locals {
  name_prefix = "${var.project_name}-${var.environment}"
  common_tags = merge(var.tags, {
    Project     = "MotorClub"
    Environment = var.environment
    ManagedBy   = "Terraform"
    Component   = "lambda-api"
  })

  lambda_env = merge(
    {
      ENVIRONMENT                     = var.environment
      LOG_LEVEL                       = "INFO"
      SERVICE_NAME                    = "motorclub-api"
      AUTH_PROVIDER                   = var.auth_provider
      DATABASE_URL                    = var.database_url
      BACKEND_CORS_ORIGINS            = var.backend_cors_origins
      MEDIA_STORAGE_PROVIDER          = "s3"
      S3_MEDIA_BUCKET                 = var.media_bucket_name
      MEDIA_BASE_URL                  = var.media_base_url
      S3_PRESIGNED_URL_EXPIRY_SECONDS = "300"
      MAX_IMAGE_UPLOAD_BYTES          = "10485760"
      MAX_VIDEO_UPLOAD_BYTES          = "157286400"
      REKOGNITION_MODE                = "aws"
      MEDIA_DISTRIBUTION_ID           = var.media_distribution_id
      UPLOAD_DIR                      = "/tmp/uploads"
      RATE_LIMIT_TABLE                = aws_dynamodb_table.rate_limit.name
      VEHICLE_DATA_KEY_SECRET_ARN     = aws_secretsmanager_secret.vehicle_data_key.arn
      APNS_SECRET_ARN                 = aws_secretsmanager_secret.apns.arn
    },
    var.auth_provider == "cognito" ? merge({
      COGNITO_USER_POOL_ID  = var.cognito_user_pool_id
      COGNITO_CLIENT_ID     = var.cognito_client_id
      COGNITO_CLIENT_SECRET = var.cognito_client_secret
      COGNITO_DOMAIN        = var.cognito_domain != null ? var.cognito_domain : ""
      }, var.apple_sign_in_enabled ? {
      APPLE_SIGN_IN_ENABLED = "true"
      } : {}, var.resend_secret_arn != "" ? {
      RESEND_SECRET_ARN = var.resend_secret_arn
      RESEND_FROM_EMAIL = var.resend_from_email
      RESEND_FROM_NAME  = var.resend_from_name
      APP_URL           = var.app_url
      APP_NAME          = "MotorClub"
      } : {}) : {
      JWT_SECRET         = var.jwt_secret
      JWT_ALGORITHM      = "HS256"
      JWT_EXPIRE_MINUTES = "1440"
    },
    var.turnstile_site_key != "" && var.turnstile_secret_key != "" ? {
      TURNSTILE_SITE_KEY   = var.turnstile_site_key
      TURNSTILE_SECRET_KEY = var.turnstile_secret_key
    } : {}
  )
}

resource "aws_dynamodb_table" "rate_limit" {
  name         = "${local.name_prefix}-rate-limit"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "pk"

  attribute {
    name = "pk"
    type = "S"
  }

  ttl {
    attribute_name = "expires_at"
    enabled        = true
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-rate-limit"
  })
}

data "aws_iam_policy_document" "lambda_rate_limit" {
  statement {
    sid    = "RateLimitTableAccess"
    effect = "Allow"
    actions = [
      "dynamodb:GetItem",
      "dynamodb:PutItem",
      "dynamodb:UpdateItem",
    ]
    resources = [aws_dynamodb_table.rate_limit.arn]
  }
}

resource "aws_iam_role_policy" "lambda_rate_limit" {
  name   = "${local.name_prefix}-api-lambda-rate-limit"
  role   = aws_iam_role.lambda.id
  policy = data.aws_iam_policy_document.lambda_rate_limit.json
}

resource "aws_iam_role" "lambda" {
  name               = "${local.name_prefix}-api-lambda-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-api-lambda-role"
  })
}

resource "aws_iam_role_policy_attachment" "lambda_basic" {
  role       = aws_iam_role.lambda.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy" "lambda_s3_media" {
  name   = "${local.name_prefix}-api-lambda-s3"
  role   = aws_iam_role.lambda.id
  policy = data.aws_iam_policy_document.lambda_s3_media.json
}

resource "aws_iam_role_policy" "lambda_cognito" {
  count = var.auth_provider == "cognito" ? 1 : 0

  name   = "${local.name_prefix}-api-lambda-cognito"
  role   = aws_iam_role.lambda.id
  policy = data.aws_iam_policy_document.lambda_cognito[0].json
}

data "aws_iam_policy_document" "lambda_resend" {
  count = var.auth_provider == "cognito" && var.resend_secret_arn != "" ? 1 : 0

  statement {
    sid    = "ResendSecretRead"
    effect = "Allow"
    actions = [
      "secretsmanager:GetSecretValue",
    ]
    resources = [var.resend_secret_arn]
  }
}

resource "aws_iam_role_policy" "lambda_resend" {
  count = var.auth_provider == "cognito" && var.resend_secret_arn != "" ? 1 : 0

  name   = "${local.name_prefix}-api-lambda-resend"
  role   = aws_iam_role.lambda.id
  policy = data.aws_iam_policy_document.lambda_resend[0].json
}

resource "aws_cloudwatch_log_group" "api" {
  name              = "/aws/lambda/${local.name_prefix}-api"
  retention_in_days = var.log_retention_days

  tags = merge(local.common_tags, {
    Name = "/aws/lambda/${local.name_prefix}-api"
  })
}

resource "aws_lambda_function" "api" {
  # Images are deployed with the AWS CLI from a commit tag. Terraform must not roll them back.
  lifecycle {
    ignore_changes = [image_uri]
  }

  function_name = "${local.name_prefix}-api"
  role          = aws_iam_role.lambda.arn
  package_type  = "Image"
  image_uri     = var.image_uri
  memory_size   = var.memory_size
  timeout       = var.timeout

  environment {
    variables = local.lambda_env
  }

  depends_on = [
    aws_cloudwatch_log_group.api,
    aws_iam_role_policy_attachment.lambda_basic,
  ]

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-api"
  })
}

resource "aws_apigatewayv2_api" "http" {
  name          = "${local.name_prefix}-http-api"
  protocol_type = "HTTP"

  cors_configuration {
    # Any address, because API Gateway refuses capacitor://localhost, where the iPhone app runs. The list that counts is
    # BACKEND_CORS_ORIGINS: every preflight reaches the API too, which answers 400 to an address that is not on it, so
    # another site can only read what a guest may. The API uses no cookies; "*" and credentials cannot go together.
    allow_credentials = false
    # Named, never beside "*": API Gateway then stops treating "*" as any header and refuses the site's own requests.
    # A new request header in the frontend has to be added here first.
    allow_headers = ["authorization", "content-type"]
    allow_methods = ["*"]
    allow_origins = ["*"]
    # Browsers cap this at two hours. Every API call carries a token, so without it each one waits on a preflight.
    max_age = 7200
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-http-api"
  })
}

resource "aws_apigatewayv2_integration" "lambda" {
  api_id                 = aws_apigatewayv2_api.http.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.api.invoke_arn
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "default" {
  api_id    = aws_apigatewayv2_api.http.id
  route_key = "$default"
  target    = "integrations/${aws_apigatewayv2_integration.lambda.id}"
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.http.id
  name        = "$default"
  auto_deploy = true

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-http-api-default"
  })
}

resource "aws_lambda_permission" "apigw" {
  statement_id  = "AllowExecutionFromAPIGateway"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.http.execution_arn}/*/*"
}

resource "aws_apigatewayv2_domain_name" "api" {
  count = var.enable_api_custom_domain ? 1 : 0

  domain_name = var.api_custom_domain

  domain_name_configuration {
    certificate_arn = var.api_certificate_arn
    endpoint_type   = "REGIONAL"
    security_policy = "TLS_1_2"
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-api-domain"
  })
}

resource "aws_apigatewayv2_api_mapping" "api" {
  count = var.enable_api_custom_domain ? 1 : 0

  api_id      = aws_apigatewayv2_api.http.id
  domain_name = aws_apigatewayv2_domain_name.api[0].id
  stage       = aws_apigatewayv2_stage.default.name
}

# Content bots (backend app/services/bots.py): every 30 minutes the function gets {"motorclub_task": "bot_tick"}.
# app/handler.py turns it into an internal request; nothing is published while the bots are off in the admin
# console, and the backend keeps to 08:00–23:00 Israel time.
resource "aws_cloudwatch_event_rule" "bot_tick" {
  name                = "${local.name_prefix}-bot-tick"
  description         = "MotorClub content bots tick"
  schedule_expression = "rate(30 minutes)"
  tags                = var.tags
}

resource "aws_cloudwatch_event_target" "bot_tick" {
  rule  = aws_cloudwatch_event_rule.bot_tick.name
  arn   = aws_lambda_function.api.arn
  input = jsonencode({ motorclub_task = "bot_tick" })
}

resource "aws_lambda_permission" "bot_tick" {
  statement_id  = "AllowEventBridgeBotTick"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.bot_tick.arn
}

# Vehicle passport (backend app/services/vehicle_secrets.py): a random 32-byte key that encrypts stored licence
# plates and signs reminder links. Terraform creates the secret only; its value is set once with the AWS CLI, so the
# key never sits in Terraform state. Losing it only means owners re-enter their plate.
resource "aws_secretsmanager_secret" "vehicle_data_key" {
  name                    = "motorclub/prod/vehicle-data-key"
  description             = "MotorClub vehicle passport: encrypts stored licence plates, signs reminder links"
  recovery_window_in_days = 30
  tags                    = var.tags

  lifecycle {
    prevent_destroy = true
  }
}

data "aws_iam_policy_document" "lambda_vehicle_data_key" {
  statement {
    sid       = "VehicleDataKeyRead"
    effect    = "Allow"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.vehicle_data_key.arn]
  }
}

resource "aws_iam_role_policy" "lambda_vehicle_data_key" {
  name   = "${local.name_prefix}-api-lambda-vehicle-data-key"
  role   = aws_iam_role.lambda.id
  policy = data.aws_iam_policy_document.lambda_vehicle_data_key.json
}

# Pushes to the iPhone app (backend app/services/push.py), sent straight to Apple. The secret holds the APNs key as
# JSON {"key_id", "team_id", "private_key"}; like the vehicle key, its value is set once with the AWS CLI and never
# sits in Terraform state. Without a value nothing is sent.
resource "aws_secretsmanager_secret" "apns" {
  name                    = "motorclub/prod/apns"
  description             = "MotorClub iPhone app: the Apple Push Notification service key"
  recovery_window_in_days = 30
  tags                    = var.tags

  lifecycle {
    prevent_destroy = true
  }
}

# A request that created notifications hands their ids to an asynchronous run of this same function, so sending
# them never slows the request down.
data "aws_iam_policy_document" "lambda_push" {
  statement {
    sid       = "ApnsKeyRead"
    effect    = "Allow"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.apns.arn]
  }

  statement {
    sid       = "PushInvokeSelf"
    effect    = "Allow"
    actions   = ["lambda:InvokeFunction"]
    resources = [aws_lambda_function.api.arn]
  }
}

resource "aws_iam_role_policy" "lambda_push" {
  name   = "${local.name_prefix}-api-lambda-push"
  role   = aws_iam_role.lambda.id
  policy = data.aws_iam_policy_document.lambda_push.json
}

# Vehicle passport reminders (backend app/services/vehicle_care.py): every hour the function gets
# {"motorclub_task": "vehicle_hourly"}. The backend works only 09:00–21:00 Israel time and never repeats a reminder.
resource "aws_cloudwatch_event_rule" "vehicle_hourly" {
  name                = "${local.name_prefix}-vehicle-hourly"
  description         = "MotorClub vehicle passport: registry refresh and reminders"
  schedule_expression = "rate(1 hour)"
  tags                = var.tags
}

resource "aws_cloudwatch_event_target" "vehicle_hourly" {
  rule  = aws_cloudwatch_event_rule.vehicle_hourly.name
  arn   = aws_lambda_function.api.arn
  input = jsonencode({ motorclub_task = "vehicle_hourly" })
}

resource "aws_lambda_permission" "vehicle_hourly" {
  statement_id  = "AllowEventBridgeVehicleHourly"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.vehicle_hourly.arn
}

# Synced shops (backend app/services/product_feeds.py): every hour the function gets {"motorclub_task": "feed_sync"}.
# The backend syncs only the shops an admin turned on, and one run at a time.
resource "aws_cloudwatch_event_rule" "feed_sync" {
  name                = "${local.name_prefix}-feed-sync"
  description         = "MotorClub synced shops: copy products from the business's own website"
  schedule_expression = "rate(1 hour)"
  tags                = var.tags
}

resource "aws_cloudwatch_event_target" "feed_sync" {
  rule  = aws_cloudwatch_event_rule.feed_sync.name
  arn   = aws_lambda_function.api.arn
  input = jsonencode({ motorclub_task = "feed_sync" })
}

resource "aws_lambda_permission" "feed_sync" {
  statement_id  = "AllowEventBridgeFeedSync"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.feed_sync.arn
}

# Uploads nobody published (backend app/services/unused_uploads.py): every hour the function gets
# {"motorclub_task": "unused_uploads"} and deletes files that two days after their upload nothing uses and no draft holds.
resource "aws_cloudwatch_event_rule" "unused_uploads" {
  name                = "${local.name_prefix}-unused-uploads"
  description         = "MotorClub uploads: delete files that were never published"
  schedule_expression = "rate(1 hour)"
  tags                = var.tags
}

resource "aws_cloudwatch_event_target" "unused_uploads" {
  rule  = aws_cloudwatch_event_rule.unused_uploads.name
  arn   = aws_lambda_function.api.arn
  input = jsonencode({ motorclub_task = "unused_uploads" })
}

resource "aws_lambda_permission" "unused_uploads" {
  statement_id  = "AllowEventBridgeUnusedUploads"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.unused_uploads.arn
}
