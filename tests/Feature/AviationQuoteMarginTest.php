<?php

namespace Tests\Feature;

use App\Services\Aviation\QuoteMarginCalculator;
use Illuminate\Validation\ValidationException;
use InvalidArgumentException;
use Tests\TestCase;

class AviationQuoteMarginTest extends TestCase
{
    private function input(): array
    {
        return [
            'unit_cost' => '100', 'quantity' => 2, 'cost_currency' => 'EUR',
            'quote_currency' => 'USD', 'currency_places' => 2, 'buyer_id' => 9,
            'condition' => 'NE', 'aog' => true,
            'exchange_rate' => ['id' => 5, 'base' => 'EUR', 'quote' => 'USD', 'rate' => '1.25'],
            'rules' => [[
                'id' => 1, 'currency' => 'USD', 'margin_rate' => '0.20',
                'handling_fee' => '10', 'freight_fee' => '2.25',
            ]],
        ];
    }

    public function test_calculates_exact_margin_with_fees_and_stored_fx(): void
    {
        $this->assertSame([
            'currency' => 'USD', 'rule_id' => 1, 'exchange_rate_id' => 5,
            'cost' => '262.25', 'price' => '314.70', 'margin' => '52.45',
        ], app(QuoteMarginCalculator::class)->calculate($this->input()));
    }

    public function test_selects_specific_rule_and_excludes_the_upper_band_limit(): void
    {
        $input = $this->input();
        $input['rules'][] = [
            'id' => 2, 'currency' => 'USD', 'margin_rate' => '0.01',
            'buyer_id' => 9, 'condition' => 'ne', 'aog' => true,
            'min_cost' => '250', 'max_cost' => '300', 'min_margin' => '70',
        ];
        $service = app(QuoteMarginCalculator::class);
        $this->assertSame('320.00', $service->calculate($input)['price']);
        $this->assertSame(1, $service->calculate(array_replace($input, ['unit_cost' => '120']))['rule_id']);
        $this->assertSame(1, $service->calculate(array_replace($input, ['aog' => false]))['rule_id']);
    }

    public function test_rounds_up_and_does_not_require_fx_for_the_same_currency(): void
    {
        $input = array_replace($this->input(), [
            'unit_cost' => '1.001', 'quantity' => 1, 'cost_currency' => 'USD',
            'exchange_rate' => null, 'rules' => [['id' => 1, 'currency' => 'USD', 'margin_rate' => '0.20']],
        ]);

        $this->assertSame([
            'currency' => 'USD', 'rule_id' => 1, 'exchange_rate_id' => null,
            'cost' => '1.01', 'price' => '1.22', 'margin' => '0.21',
        ], app(QuoteMarginCalculator::class)->calculate($input));
    }

    public function test_rejects_ambiguous_rules(): void
    {
        $input = $this->input();
        $input['rules'][] = ['id' => 2, 'currency' => 'USD', 'margin_rate' => '0.25'];

        $this->expectException(InvalidArgumentException::class);
        $this->expectExceptionMessage('equally specific');
        app(QuoteMarginCalculator::class)->calculate($input);
    }

    public function test_rejects_cross_currency_inputs_without_the_stored_rate(): void
    {
        $this->expectException(InvalidArgumentException::class);
        $this->expectExceptionMessage('stored exchange rate');
        app(QuoteMarginCalculator::class)->calculate(array_replace($this->input(), ['exchange_rate' => null]));
    }

    public function test_rejects_money_passed_as_a_json_number(): void
    {
        $this->expectException(ValidationException::class);
        app(QuoteMarginCalculator::class)->calculate(array_replace($this->input(), ['unit_cost' => 100.01]));
    }
}
