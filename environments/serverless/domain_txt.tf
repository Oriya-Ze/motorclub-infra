# The domain's own TXT record. Route 53 keeps all TXT values of a name in one record, so Google's site verification
# (added by hand) sits here with SPF. Apple checks SPF on the domain before it forwards mail to members who hide
# their address with Sign in with Apple.
resource "aws_route53_record" "root_txt" {
  count   = var.manage_route53_records ? 1 : 0
  zone_id = local.route53_zone_id
  name    = var.domain_name
  type    = "TXT"
  ttl     = 300
  records = [
    var.google_site_verification,
    "v=spf1 include:amazonses.com ~all",
  ]
}
