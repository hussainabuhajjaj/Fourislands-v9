import ssl
import unittest
from unittest.mock import patch

from send_alert import send_alert


RELAY = {
    "ALERT_EMAIL": "operator@example.test",
    "ALERT_SMTP_FROM": "monitor@example.test",
    "ALERT_SMTP_HOST": "relay.example.test",
    "ALERT_SMTP_USERNAME": "monitor",
    "ALERT_SMTP_PASSWORD": "test-only",
}


class SendAlertTests(unittest.TestCase):
    def test_port_465_validates_tls_when_connecting(self):
        config = {**RELAY, "ALERT_SMTP_PORT": "465"}
        with patch.dict("os.environ", config, clear=True), patch("smtplib.SMTP_SSL") as connect:
            send_alert("Test alert", "Test body")

        self.assertEqual(connect.call_args.args, ("relay.example.test", 465))
        self.assertTrue(connect.call_args.kwargs["context"].check_hostname)
        smtp = connect.return_value.__enter__.return_value
        smtp.starttls.assert_not_called()
        smtp.send_message.assert_called_once()

    def test_starttls_precedes_authentication_and_delivery(self):
        with patch.dict("os.environ", RELAY, clear=True), patch("smtplib.SMTP") as connect:
            send_alert("Test alert", "Test body")

        connect.assert_called_once_with("relay.example.test", 587, timeout=10)
        smtp = connect.return_value.__enter__.return_value
        self.assertEqual([call[0] for call in smtp.method_calls], ["starttls", "login", "send_message"])
        self.assertEqual(smtp.starttls.call_args.kwargs["context"].verify_mode, ssl.CERT_REQUIRED)
        message = smtp.send_message.call_args.args[0]
        self.assertEqual(message["From"], RELAY["ALERT_SMTP_FROM"])
        self.assertEqual(message["To"], RELAY["ALERT_EMAIL"])

    def test_partial_credentials_are_rejected_before_connecting(self):
        config = {**RELAY, "ALERT_SMTP_PASSWORD": ""}
        with patch.dict("os.environ", config, clear=True), patch("smtplib.SMTP") as connect:
            with self.assertRaises(ValueError):
                send_alert("Test alert", "Test body")
        connect.assert_not_called()


if __name__ == "__main__":
    unittest.main()
