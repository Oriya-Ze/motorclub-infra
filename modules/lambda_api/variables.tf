variable "project_name" {
  type = string
}

variable "environment" {
  type = string
}

variable "image_uri" {
  description = "Full ECR image URI including tag for the API Lambda container"
  type        = string
}

variable "database_url" {
  description = "Neon PostgreSQL URL (postgresql+asyncpg://...)"
  type        = string
  sensitive   = true
}

variable "auth_provider" {
  description = "Authentication provider: cognito or local"
  type        = string
  default     = "cognito"

  validation {
    condition     = contains(["cognito", "local"], var.auth_provider)
    error_message = "auth_provider must be cognito or local."
  }
}

variable "jwt_secret" {
  description = "JWT signing secret when AUTH_PROVIDER=local"
  type        = string
  sensitive   = true
  default     = null
}

variable "cognito_user_pool_id" {
  type    = string
  default = null
}

variable "cognito_user_pool_arn" {
  type    = string
  default = null
}

variable "cognito_client_id" {
  type    = string
  default = null
}

variable "cognito_client_secret" {
  type      = string
  sensitive = true
  default   = null
}

variable "cognito_domain" {
  description = "Cognito Hosted UI domain prefix for OAuth (empty when disabled)"
  type        = string
  default     = ""
}

variable "backend_cors_origins" {
  type = string
}

variable "media_bucket_name" {
  type = string
}

variable "media_base_url" {
  type = string
}

variable "media_distribution_id" {
  description = "CloudFront distribution whose cache is cleared when a public image is removed or restored"
  type        = string
  default     = ""
}

variable "memory_size" {
  type    = number
  default = 512
}

variable "timeout" {
  type    = number
  default = 30
}

variable "log_retention_days" {
  type    = number
  default = 14
}

variable "tags" {
  type    = map(string)
  default = {}
}

variable "api_custom_domain" {
  description = "Custom domain for the HTTP API (e.g. api.motorclub.co.il)"
  type        = string
  default     = null
}

variable "enable_api_custom_domain" {
  description = "Create API Gateway custom domain mapping"
  type        = bool
  default     = false
}

variable "api_certificate_arn" {
  description = "Validated ACM certificate ARN in the API region for api_custom_domain"
  type        = string
  default     = null
}

variable "resend_secret_arn" {
  description = "Secrets Manager ARN for Resend API key (signup verification emails)"
  type        = string
  default     = ""
}

variable "resend_from_email" {
  type    = string
  default = ""
}

variable "resend_from_name" {
  type    = string
  default = "MotorClub"
}

variable "app_url" {
  type    = string
  default = ""
}

variable "apple_sign_in_enabled" {
  description = "Shows the Apple button on the sign-in page"
  type        = bool
  default     = false
}

variable "turnstile_site_key" {
  description = "Cloudflare Turnstile site key (public). Leave empty to disable CAPTCHA."
  type        = string
  default     = ""
}

variable "turnstile_secret_key" {
  description = "Cloudflare Turnstile secret key. Required when turnstile_site_key is set."
  type        = string
  default     = ""
  sensitive   = true
}
