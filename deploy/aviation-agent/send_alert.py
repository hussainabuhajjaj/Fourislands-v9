import os
import smtplib
import ssl
import sys
from email.message import EmailMessage


def send_alert(subject, body):
    host = os.environ["ALERT_SMTP_HOST"]
    port = int(os.environ.get("ALERT_SMTP_PORT", "587"))
    sender = os.environ["ALERT_SMTP_FROM"]
    recipient = os.environ["ALERT_EMAIL"]
    username = os.environ.get("ALERT_SMTP_USERNAME", "")
    password = os.environ.get("ALERT_SMTP_PASSWORD", "")
    if not sender or bool(username) != bool(password):
        raise ValueError("Set the relay sender and both authentication fields if required.")

    message = EmailMessage()
    message["From"] = sender
    message["To"] = recipient
    message["Subject"] = subject
    message.set_content(body)

    context = ssl.create_default_context()
    if port == 465:
        connection = smtplib.SMTP_SSL(host, port, timeout=10, context=context)
    else:
        connection = smtplib.SMTP(host, port, timeout=10)
    with connection as smtp:
        if port != 465:
            smtp.starttls(context=context)
        if username:
            smtp.login(username, password)
        smtp.send_message(message)


if __name__ == "__main__":
    try:
        send_alert(*sys.argv[1:])
    except (KeyError, ValueError, OSError, smtplib.SMTPException) as error:
        raise SystemExit(f"SMTP alert failed ({type(error).__name__}).") from None
