<?php

namespace App\Services\Aviation;

use Brick\Math\BigDecimal;
use Brick\Math\RoundingMode;
use Illuminate\Support\Facades\Validator;
use InvalidArgumentException;

final class QuoteMarginCalculator
{
    public function calculate(array $input): array
    {
        $decimal = ['string', 'regex:/\A-?\d{1,18}(?:\.\d{1,8})?\z/'];
        $currency = ['string', 'regex:/\A[A-Z]{3}\z/'];
        $id = ['integer:strict', 'min:1'];
        $data = Validator::make($input, [
            'unit_cost' => ['required', ...$decimal],
            'quantity' => 'required|integer:strict|min:1|max:2147483647',
            'cost_currency' => ['required', ...$currency],
            'quote_currency' => ['required', ...$currency],
            'currency_places' => 'required|integer:strict|between:0,4',
            'buyer_id' => ['required', ...$id],
            'condition' => 'required|string',
            'aog' => 'required|boolean:strict',
            'rules' => 'required|array|min:1|max:500',
            'rules.*' => 'array:id,currency,margin_rate,min_cost,max_cost,min_margin,handling_fee,freight_fee,buyer_id,condition,aog',
            'rules.*.id' => ['required', ...$id],
            'rules.*.currency' => ['required', ...$currency],
            'rules.*.margin_rate' => ['required', ...$decimal],
            'rules.*.min_cost' => $decimal,
            'rules.*.max_cost' => ['nullable', ...$decimal],
            'rules.*.min_margin' => $decimal,
            'rules.*.handling_fee' => $decimal,
            'rules.*.freight_fee' => $decimal,
            'rules.*.buyer_id' => ['nullable', ...$id],
            'rules.*.condition' => 'nullable|string',
            'rules.*.aog' => 'nullable|boolean:strict',
            'exchange_rate' => 'nullable|array:id,base,quote,rate',
            'exchange_rate.id' => ['required_with:exchange_rate', ...$id],
            'exchange_rate.base' => ['required_with:exchange_rate', ...$currency],
            'exchange_rate.quote' => ['required_with:exchange_rate', ...$currency],
            'exchange_rate.rate' => ['required_with:exchange_rate', ...$decimal],
        ])->validate();

        $unitCost = BigDecimal::of($data['unit_cost']);
        if ($unitCost->isNegative()) {
            throw new InvalidArgumentException('Unit cost must be nonnegative.');
        }

        $rate = $data['exchange_rate'] ?? null;
        $convertedCost = $unitCost->multipliedBy($data['quantity']);
        if ($data['cost_currency'] !== $data['quote_currency']) {
            if ($rate === null || $rate['base'] !== $data['cost_currency']
                || $rate['quote'] !== $data['quote_currency'] || !BigDecimal::of($rate['rate'])->isPositive()) {
                throw new InvalidArgumentException('A stored exchange rate for the requested currencies is required.');
            }
            $convertedCost = $convertedCost->multipliedBy($rate['rate']);
        } elseif ($rate !== null) {
            throw new InvalidArgumentException('An exchange rate is only used for cross-currency quotes.');
        }

        $rule = $this->matchingRule($data, $convertedCost);
        $scale = $data['currency_places'];
        $cost = $convertedCost->plus($rule['handling_fee'])->plus($rule['freight_fee'])
            ->toScale($scale, RoundingMode::Ceiling);
        // margin_rate is markup on cost (decided 2 December 2026): 0.15 on 1000 quotes 1150.
        $percentagePrice = $cost->multipliedBy(BigDecimal::one()->plus($rule['margin_rate']))->toScale($scale, RoundingMode::Ceiling);
        $minimumPrice = $cost->plus($rule['min_margin'])->toScale($scale, RoundingMode::Ceiling);
        $price = BigDecimal::max($percentagePrice, $minimumPrice);

        return [
            'currency' => $data['quote_currency'],
            'rule_id' => $rule['id'],
            'exchange_rate_id' => $rate['id'] ?? null,
            'cost' => (string) $cost,
            'price' => (string) $price,
            'margin' => (string) $price->minus($cost),
        ];
    }

    private function matchingRule(array $data, BigDecimal $cost): array
    {
        $matches = [];
        foreach ($data['rules'] as $rule) {
            foreach (['min_cost', 'min_margin', 'handling_fee', 'freight_fee', 'margin_rate'] as $field) {
                $rule[$field] = BigDecimal::of($rule[$field] ?? '0');
                if ($rule[$field]->isNegative()) {
                    throw new InvalidArgumentException("Invalid margin rule {$rule['id']}.");
                }
            }
            $maxCost = isset($rule['max_cost']) ? BigDecimal::of($rule['max_cost']) : null;
            if ($rule['margin_rate']->isGreaterThanOrEqualTo(1)
                || ($maxCost !== null && $maxCost->isLessThanOrEqualTo($rule['min_cost']))) {
                throw new InvalidArgumentException("Invalid margin rule {$rule['id']}.");
            }

            if ($rule['currency'] !== $data['quote_currency']
                || $cost->isLessThan($rule['min_cost'])
                || ($maxCost !== null && $cost->isGreaterThanOrEqualTo($maxCost))
                || (isset($rule['buyer_id']) && $rule['buyer_id'] !== $data['buyer_id'])
                || (isset($rule['condition']) && strcasecmp($rule['condition'], $data['condition']) !== 0)
                || (isset($rule['aog']) && $rule['aog'] !== $data['aog'])) {
                continue;
            }

            $specificity = (int) isset($rule['buyer_id']) + (int) isset($rule['condition']) + (int) isset($rule['aog']);
            $matches[$specificity][] = $rule;
        }

        if ($matches === []) {
            throw new InvalidArgumentException('No margin rule matches this quote.');
        }

        $best = $matches[max(array_keys($matches))];
        if (count($best) !== 1) {
            throw new InvalidArgumentException('Multiple equally specific margin rules match this quote.');
        }

        return $best[0];
    }
}
