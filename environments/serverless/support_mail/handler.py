"""Forwards mail sent to support@ to the owner's own mailbox.

SES stores each message in S3 and then calls this. The copy goes out from support@ itself, because SES sends only from
the domain it verified and the writer's own domain would fail DMARC, with the writer in Reply-To. The body and the
attachments pass through as they are. Logs carry the message id only, never who wrote or what.
"""

import os
import re
from email import policy
from email.header import Header, decode_header, make_header
from email.parser import BytesParser
from email.utils import formataddr, getaddresses

import boto3

MARK = "X-MotorClub-Forwarded"
# Everything else is dropped: signatures no longer match, and SES refuses a message with a header it sees twice.
KEEP = ("Date", "In-Reply-To", "References", "MIME-Version", "Content-Type", "Content-Transfer-Encoding",
        "Content-Disposition", "Content-Language")
ADDRESS = re.compile(r"[^\s@<>,;]+@[^\s@<>,;]+\.[^\s@<>,;]+")


def _text(value) -> str:
    """A header as readable text on one line, also when its encoding is broken."""
    try:
        value = str(make_header(decode_header(value or "")))
    except (LookupError, ValueError):
        value = str(value)
    return " ".join(value.encode("utf-8", "replace").decode("utf-8").split())


def _first_address(value) -> tuple[str, str] | None:
    for name, address in getaddresses([str(value or "")]):
        if address.isascii() and ADDRESS.fullmatch(address):
            return _text(name), address
    return None


def build_forward(raw: bytes, sender: str, recipient: str, *, spam: bool = False) -> bytes | None:
    """The message to send, or None for one of our own copies coming back."""
    message = BytesParser(policy=policy.compat32).parsebytes(raw)
    if message[MARK]:
        return None
    writer = _first_address(message["From"])
    reply_to = _first_address(message["Reply-To"]) or writer
    subject = _text(message["Subject"]) or "(ללא נושא)"
    kept = {name: message[name] for name in KEEP if message[name]}
    for name in set(message.keys()):
        del message[name]

    shown = (writer[0] or writer[1]) if writer else "שולח לא ידוע"
    message["From"] = formataddr((f"{shown} (MotorClub)", sender), charset="utf-8")
    message["To"] = recipient
    if reply_to:
        message["Reply-To"] = formataddr(reply_to, charset="utf-8")
    message["Subject"] = Header(f"[חשוד כספאם] {subject}" if spam else subject, "utf-8")
    message[MARK] = "1"
    for name, value in kept.items():
        message[name] = value
    return message.as_bytes()


def _is_bounce(source: str) -> bool:
    # A copy that could not be delivered comes back to support@. Forwarding that would go round in circles.
    source = source.lower()
    return not source or (source.startswith("mailer-daemon@") and source.endswith("amazonses.com"))


def handler(event, _context):
    s3, ses = boto3.client("s3"), boto3.client("sesv2")
    sender, recipient = os.environ["SUPPORT_ADDRESS"], os.environ["FORWARD_TO"]
    for record in event["Records"]:
        mail, receipt = record["ses"]["mail"], record["ses"]["receipt"]
        message_id = mail["messageId"]
        if _is_bounce(mail.get("source") or ""):
            print(f"skipped {message_id}: bounce")
            continue
        if receipt.get("virusVerdict", {}).get("status") == "FAIL":
            print(f"skipped {message_id}: virus")
            continue
        raw = s3.get_object(Bucket=os.environ["MAIL_BUCKET"], Key=f"support/{message_id}")["Body"].read()
        forward = build_forward(raw, sender, recipient, spam=receipt.get("spamVerdict", {}).get("status") == "FAIL")
        if forward is None:
            print(f"skipped {message_id}: already forwarded")
            continue
        ses.send_email(
            FromEmailAddress=sender,
            Destination={"ToAddresses": [recipient]},
            Content={"Raw": {"Data": forward}},
        )
        print(f"forwarded {message_id}")
