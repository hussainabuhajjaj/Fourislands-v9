import unittest

from fastapi.testclient import TestClient

from app import app


class MarginTests(unittest.TestCase):
    def setUp(self):
        self.client = TestClient(app)
        self.request = {
            "unit_cost": "100", "quantity": 2, "cost_currency": "EUR",
            "quote_currency": "USD", "currency_places": 2,
            "buyer_id": 9, "condition": "NE", "aog": True,
            "exchange_rate": {"id": 5, "base": "EUR", "quote": "USD", "rate": "1.25"},
            "rules": [{
                "id": 1, "currency": "USD", "margin_rate": "0.20",
                "handling_fee": "10", "freight_fee": "2.25",
            }],
        }

    def calculate(self):
        return self.client.post("/calculate", json=self.request)

    def test_stored_fx_fees_and_percentage_floor(self):
        response = self.calculate()
        self.assertEqual(response.status_code, 200, response.text)
        self.assertEqual(response.json(), {
            "currency": "USD", "rule_id": 1, "exchange_rate_id": 5,
            "cost": "262.25", "price": "327.82", "margin": "65.57",
        })

    def test_buyer_condition_urgency_price_band_and_flat_floor(self):
        specific = {
            "id": 2, "currency": "USD", "margin_rate": "0.01",
            "buyer_id": 9, "condition": "ne", "aog": True,
            "min_cost": "250", "max_cost": "300", "min_margin": "70",
        }
        self.request["rules"].append(specific)
        quote = self.calculate().json()
        self.assertEqual(quote["rule_id"], 2)
        self.assertEqual(quote["price"], "320.00")
        self.request["unit_cost"] = "120"
        self.assertEqual(self.calculate().json()["rule_id"], 1)
        self.request["unit_cost"] = "100"
        self.request["aog"] = False
        self.assertEqual(self.calculate().json()["rule_id"], 1)

    def test_same_currency_and_upward_rounding(self):
        self.request.update(unit_cost="1.001", quantity=1, cost_currency="USD", exchange_rate=None)
        self.request["rules"] = [{"id": 1, "currency": "USD", "margin_rate": "0.20"}]
        quote = self.calculate().json()
        self.assertEqual((quote["cost"], quote["price"], quote["exchange_rate_id"]), ("1.01", "1.27", None))

    def test_ambiguous_and_missing_rules(self):
        self.request["rules"].append(dict(self.request["rules"][0], id=2))
        self.assertIn("equally specific", self.calculate().json()["detail"])
        for rule in self.request["rules"]:
            rule["currency"] = "EUR"
        self.assertIn("No margin rule", self.calculate().json()["detail"])

    def test_rejects_missing_fx_numeric_json_and_invalid_margin(self):
        for changes in [
            {"exchange_rate": None},
            {"exchange_rate": {"id": 5, "base": "USD", "quote": "EUR", "rate": "1.25"}},
            {"unit_cost": 100.01},
            {"unit_cost": "-1"},
            {"unit_cost": "NaN"},
            {"quantity": 0},
            {"rules": [{"id": 1, "currency": "USD", "margin_rate": "1"}]},
        ]:
            with self.subTest(changes=changes):
                response = self.client.post("/calculate", json={**self.request, **changes})
                self.assertEqual(response.status_code, 422, response.text)


if __name__ == "__main__":
    unittest.main()
