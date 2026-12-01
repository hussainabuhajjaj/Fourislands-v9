<?php

namespace Tests\Feature;

use App\Services\Aviation\SupplierQuoteParser;
use PHPUnit\Framework\TestCase;

class AviationSupplierQuoteParserTest extends TestCase
{
    public function test_records_only_explicit_fields(): void
    {
        $source = "Unit price: usd 100.25\r\nCondition: ne\r\nCertificates: CoC, EASA Form 1\r\nMOQ: 2\r\nValid until UTC: 2099-01-01 12:30";
        $this->assertSame([
            'price' => '100.25', 'currency' => 'USD', 'condition' => 'NE',
            'certs_offered' => ['CoC', 'EASA Form 1'], 'moq' => 2,
            'valid_until' => '2099-01-01T12:30:00+00:00',
            'confidence' => '1', 'review_reasons' => [],
        ], (new SupplierQuoteParser)->parse($source));
    }

    public function test_ambiguous_or_missing_fields_require_review(): void
    {
        $quote = (new SupplierQuoteParser)->parse(
            "Unit price: USD 10\nUnit price: EUR 20\nCertificates: none\nMOQ: 0\nValid until UTC: 2099-02-30 09:00"
        );
        $this->assertNull($quote['price']);
        $this->assertSame([], $quote['certs_offered']);
        $this->assertSame('0', $quote['confidence']);
        $this->assertSame(['unit_price_or_currency', 'condition', 'moq', 'validity'], $quote['review_reasons']);
    }
}
