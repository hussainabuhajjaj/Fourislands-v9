from dataclasses import dataclass
from decimal import Decimal, ROUND_CEILING, localcontext


@dataclass(frozen=True)
class MarginRule:
    id: int
    currency: str
    margin_rate: Decimal
    min_cost: Decimal = Decimal(0)
    max_cost: Decimal | None = None
    min_margin: Decimal = Decimal(0)
    handling_fee: Decimal = Decimal(0)
    freight_fee: Decimal = Decimal(0)
    buyer_id: int | None = None
    condition: str | None = None
    aog: bool | None = None


@dataclass(frozen=True)
class ExchangeRate:
    id: int
    base: str
    quote: str
    rate: Decimal


def calculate_margin(
    *,
    unit_cost: Decimal,
    quantity: int,
    cost_currency: str,
    quote_currency: str,
    currency_places: int,
    buyer_id: int,
    condition: str,
    aog: bool,
    rules: list[MarginRule],
    exchange_rate: ExchangeRate | None = None,
) -> dict:
    if not unit_cost.is_finite() or unit_cost < 0 or quantity < 1 or not 0 <= currency_places <= 4:
        raise ValueError("Invalid cost, quantity, or currency precision")
    if cost_currency != quote_currency:
        if (
            exchange_rate is None
            or (exchange_rate.base, exchange_rate.quote) != (cost_currency, quote_currency)
            or not exchange_rate.rate.is_finite()
            or exchange_rate.rate <= 0
        ):
            raise ValueError("A stored exchange rate for the requested currencies is required")
    elif exchange_rate is not None:
        raise ValueError("An exchange rate is only used for cross-currency quotes")

    for rule in rules:
        amounts = (rule.min_cost, rule.min_margin, rule.handling_fee, rule.freight_fee)
        if (
            any(not amount.is_finite() or amount < 0 for amount in amounts)
            or not rule.margin_rate.is_finite()
            or not 0 <= rule.margin_rate < 1
            or (rule.max_cost is not None and (
                not rule.max_cost.is_finite() or rule.max_cost <= rule.min_cost
            ))
        ):
            raise ValueError(f"Invalid margin rule {rule.id}")

    with localcontext() as context:
        context.prec = 50
        converted_cost = unit_cost * quantity
        if exchange_rate is not None:
            converted_cost *= exchange_rate.rate
        candidates = [
            rule for rule in rules
            if rule.currency == quote_currency
            and rule.min_cost <= converted_cost
            and (rule.max_cost is None or converted_cost < rule.max_cost)
            and (rule.buyer_id is None or rule.buyer_id == buyer_id)
            and (rule.condition is None or rule.condition.casefold() == condition.casefold())
            and (rule.aog is None or rule.aog == aog)
        ]
        if not candidates:
            raise ValueError("No margin rule matches this quote")
        specificity = lambda rule: sum(value is not None for value in (rule.buyer_id, rule.condition, rule.aog))
        best_score = max(map(specificity, candidates))
        best = [rule for rule in candidates if specificity(rule) == best_score]
        if len(best) != 1:
            raise ValueError("Multiple equally specific margin rules match this quote")

        rule = best[0]
        tick = Decimal(1).scaleb(-currency_places)
        cost = (converted_cost + rule.handling_fee + rule.freight_fee).quantize(tick, rounding=ROUND_CEILING)
        price = max(cost / (1 - rule.margin_rate), cost + rule.min_margin).quantize(
            tick, rounding=ROUND_CEILING
        )
        return {
            "currency": quote_currency,
            "rule_id": rule.id,
            "exchange_rate_id": exchange_rate.id if exchange_rate else None,
            "cost": str(cost),
            "price": str(price),
            "margin": str(price - cost),
        }
