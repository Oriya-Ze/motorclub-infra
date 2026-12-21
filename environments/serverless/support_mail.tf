# support@motorclub.co.il: SES receives the mail, keeps a copy in a private bucket for 60 days, and a small Lambda
# forwards it to support_forward_to (terraform.tfvars, never in git). The first apply makes AWS send a confirmation
# link to that address; nothing is forwarded until it is clicked. The account's SES is in the sandbox, which is
# enough: it sends only to that one confirmed address, up to 200 messages a day.

variable "support_forward_to" {
  description = "Mailbox that receives what is sent to support@. Empty creates none of this."
  type        = string
  default     = ""
}

locals {
  support_enabled = var.support_forward_to != "" && var.manage_route53_records ? 1 : 0
  support_address = "support@${var.domain_name}"
  support_name    = "${var.project_name}-${var.environment}-support-mail"
  support_rule    = "forward-support"
  support_tags = {
    Project     = "MotorClub"
    Environment = var.environment
    ManagedBy   = "Terraform"
    Component   = "support-mail"
  }
}

data "aws_caller_identity" "support" {}

# --- The domain in SES, and the mailbox the copies go to ---

resource "aws_sesv2_email_identity" "domain" {
  count          = local.support_enabled
  email_identity = var.domain_name
  tags           = local.support_tags
}

resource "aws_route53_record" "ses_dkim" {
  count   = local.support_enabled * 3
  zone_id = local.route53_zone_id
  name    = "${aws_sesv2_email_identity.domain[0].dkim_signing_attributes[0].tokens[count.index]}._domainkey.${var.domain_name}"
  type    = "CNAME"
  ttl     = 300
  records = ["${aws_sesv2_email_identity.domain[0].dkim_signing_attributes[0].tokens[count.index]}.dkim.amazonses.com"]
}

resource "aws_sesv2_email_identity" "support_forward_to" {
  count          = local.support_enabled
  email_identity = var.support_forward_to
  tags           = local.support_tags
}

# --- Stored copies ---

resource "aws_s3_bucket" "support_mail" {
  count  = local.support_enabled
  bucket = local.support_name
  tags   = local.support_tags
}

resource "aws_s3_bucket_public_access_block" "support_mail" {
  count                   = local.support_enabled
  bucket                  = aws_s3_bucket.support_mail[0].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "support_mail" {
  count  = local.support_enabled
  bucket = aws_s3_bucket.support_mail[0].id

  rule {
    id     = "expire"
    status = "Enabled"
    filter {}
    expiration {
      days = 60
    }
  }
}

resource "aws_s3_bucket_policy" "support_mail" {
  count  = local.support_enabled
  bucket = aws_s3_bucket.support_mail[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "SesStoresMail"
      Effect    = "Allow"
      Principal = { Service = "ses.amazonaws.com" }
      Action    = "s3:PutObject"
      Resource  = "${aws_s3_bucket.support_mail[0].arn}/support/*"
      Condition = {
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.support.account_id }
      }
    }]
  })

  depends_on = [aws_s3_bucket_public_access_block.support_mail]
}

# --- The forwarder ---

data "archive_file" "support_mail" {
  type        = "zip"
  source_file = "${path.module}/support_mail/handler.py"
  output_path = "${path.module}/.terraform/support_mail.zip"
}

resource "aws_iam_role" "support_mail" {
  count = local.support_enabled
  name  = local.support_name
  tags  = local.support_tags

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "support_mail" {
  count = local.support_enabled
  name  = local.support_name
  role  = aws_iam_role.support_mail[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "s3:GetObject"
        Resource = "${aws_s3_bucket.support_mail[0].arn}/support/*"
      },
      {
        # In the sandbox SES checks the permission on the receiving address too.
        Effect = "Allow"
        Action = ["ses:SendEmail", "ses:SendRawEmail"]
        Resource = [
          aws_sesv2_email_identity.domain[0].arn,
          aws_sesv2_email_identity.support_forward_to[0].arn,
        ]
      },
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.support_mail[0].arn}:*"
      },
    ]
  })
}

resource "aws_cloudwatch_log_group" "support_mail" {
  count             = local.support_enabled
  name              = "/aws/lambda/${local.support_name}"
  retention_in_days = 30
  tags              = local.support_tags
}

resource "aws_lambda_function" "support_mail" {
  count            = local.support_enabled
  function_name    = local.support_name
  role             = aws_iam_role.support_mail[0].arn
  runtime          = "python3.13"
  handler          = "handler.handler"
  filename         = data.archive_file.support_mail.output_path
  source_code_hash = data.archive_file.support_mail.output_base64sha256
  memory_size      = 512
  timeout          = 60
  tags             = local.support_tags

  environment {
    variables = {
      SUPPORT_ADDRESS = local.support_address
      FORWARD_TO      = var.support_forward_to
      MAIL_BUCKET     = aws_s3_bucket.support_mail[0].id
    }
  }

  depends_on = [aws_cloudwatch_log_group.support_mail, aws_iam_role_policy.support_mail]
}

resource "aws_lambda_permission" "support_mail" {
  count          = local.support_enabled
  statement_id   = "AllowSes"
  action         = "lambda:InvokeFunction"
  function_name  = aws_lambda_function.support_mail[0].function_name
  principal      = "ses.amazonaws.com"
  source_account = data.aws_caller_identity.support.account_id
  source_arn     = "arn:aws:ses:${var.aws_region}:${data.aws_caller_identity.support.account_id}:receipt-rule-set/${local.support_name}:receipt-rule/${local.support_rule}"
}

# --- Receiving ---

resource "aws_ses_receipt_rule_set" "support_mail" {
  count         = local.support_enabled
  rule_set_name = local.support_name
}

resource "aws_ses_receipt_rule" "support_mail" {
  count         = local.support_enabled
  name          = local.support_rule
  rule_set_name = aws_ses_receipt_rule_set.support_mail[0].rule_set_name
  recipients    = [local.support_address]
  enabled       = true
  scan_enabled  = true

  s3_action {
    position          = 1
    bucket_name       = aws_s3_bucket.support_mail[0].id
    object_key_prefix = "support/"
  }

  lambda_action {
    position        = 2
    function_arn    = aws_lambda_function.support_mail[0].arn
    invocation_type = "Event"
  }

  depends_on = [aws_s3_bucket_policy.support_mail, aws_lambda_permission.support_mail]
}

resource "aws_ses_active_receipt_rule_set" "support_mail" {
  count         = local.support_enabled
  rule_set_name = aws_ses_receipt_rule_set.support_mail[0].rule_set_name
}

# Last, so that no mail arrives before there is a rule for it. Resend's own MX is on send.<domain> and is not touched.
resource "aws_route53_record" "root_mx" {
  count   = local.support_enabled
  zone_id = local.route53_zone_id
  name    = var.domain_name
  type    = "MX"
  ttl     = 300
  records = ["10 inbound-smtp.${var.aws_region}.amazonaws.com"]

  depends_on = [aws_ses_active_receipt_rule_set.support_mail, aws_ses_receipt_rule.support_mail]
}

resource "aws_cloudwatch_metric_alarm" "support_mail_errors" {
  count               = local.support_enabled
  alarm_name          = "${local.support_name}-errors"
  alarm_description   = "A message to support@ was not forwarded. It is kept for 60 days in the support-mail bucket."
  namespace           = "AWS/Lambda"
  metric_name         = "Errors"
  dimensions          = { FunctionName = aws_lambda_function.support_mail[0].function_name }
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alarms.arn]
  tags                = local.alarm_tags
}
