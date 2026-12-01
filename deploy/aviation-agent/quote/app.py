from decimal import Decimal
from typing import Annotated

from fastapi import FastAPI, HTTPException
from pydantic import BaseModel, BeforeValidator, ConfigDict, Field

from margin import ExchangeRate, MarginRule, calculate_margin


def decimal_string(value: object) -> object:
    if not isinstance(value, str):
        raise ValueError("Send decimal values as JSON strings")
    return value


Amount = Annotated[Decimal, BeforeValidator(decimal_string), Field(max_digits=18, decimal_places=8)]
Currency = Annotated[str, Field(pattern=r"^[A-Z]{3}$")]
RecordId = Annotated[int, Field(strict=True, gt=0)]


class StrictRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")


class RuleInput(StrictRequest):
    id: RecordId
    currency: Currency
    margin_rate: Amount
    min_cost: Amount = "0"
    max_cost: Amount | None = None
    min_margin: Amount = "0"
    handling_fee: Amount = "0"
    freight_fee: Amount = "0"
    buyer_id: RecordId | None = None
    condition: str | None = None
    aog: bool | None = None

    model_config = ConfigDict(validate_default=True)


class RateInput(StrictRequest):
    id: RecordId
    base: Currency
    quote: Currency
    rate: Amount


class MarginRequest(StrictRequest):
    unit_cost: Amount
    quantity: Annotated[int, Field(strict=True, ge=1, le=2147483647)]
    cost_currency: Currency
    quote_currency: Currency
    currency_places: Annotated[int, Field(strict=True, ge=0, le=4)]
    buyer_id: RecordId
    condition: Annotated[str, Field(min_length=1)]
    aog: bool
    rules: Annotated[list[RuleInput], Field(min_length=1, max_length=500)]
    exchange_rate: RateInput | None = None


app = FastAPI(title="Fourislands Quote Margin")


@app.post("/calculate")
def calculate(request: MarginRequest) -> dict:
    values = request.model_dump(exclude={"rules", "exchange_rate"})
    try:
        return calculate_margin(
            **values,
            rules=[MarginRule(**rule.model_dump()) for rule in request.rules],
            exchange_rate=ExchangeRate(**request.exchange_rate.model_dump()) if request.exchange_rate else None,
        )
    except ValueError as error:
        raise HTTPException(status_code=422, detail=str(error)) from error
