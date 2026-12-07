<?php

namespace App\Services\Aviation;

use DateTimeImmutable;
use DateTimeZone;

final class SupplierQuoteParser
{
    public function parse(string $text): array
    {
        $fields = [
            'price' => null, 'currency' => null, 'condition' => null,
            'certs_offered' => [], 'moq' => null, 'valid_until' => null,
        ];
        $reasons = [];

        $price = $this->onlyLine($text, 'Unit price', '([A-Z]{3})[ \t]+([0-9]{1,12}(?:\.[0-9]{1,8})?)');
        if ($price === null) {
            $reasons[] = 'unit_price_or_currency';
        } else {
            [$fields['currency'], $fields['price']] = [strtoupper($price[1]), $price[2]];
        }

        $condition = $this->onlyLine($text, 'Condition', '([A-Z][A-Z0-9\/-]{0,19})');
        if ($condition === null) {
            $reasons[] = 'condition';
        } else {
            $fields['condition'] = strtoupper($condition[1]);
        }

        $certs = $this->onlyLine($text, 'Certificates', '([^\r\n]{1,200})');
        if ($certs === null) {
            $reasons[] = 'certificates';
        } elseif (strcasecmp(trim($certs[1]), 'none') !== 0) {
            $fields['certs_offered'] = array_values(array_filter(array_map('trim', explode(',', $certs[1]))));
            if ($fields['certs_offered'] === []) {
                $reasons[] = 'certificates';
            }
        }

        $moq = $this->onlyLine($text, 'MOQ', '([1-9][0-9]{0,9})');
        if ($moq === null || (int) $moq[1] > 2147483647) {
            $reasons[] = 'moq';
        } else {
            $fields['moq'] = (int) $moq[1];
        }

        $validity = $this->onlyLine($text, 'Valid until UTC', '(\d{4}-\d{2}-\d{2} \d{2}:\d{2})');
        $date = $validity === null ? false : DateTimeImmutable::createFromFormat(
            '!Y-m-d H:i', $validity[1], new DateTimeZone('UTC')
        );
        if ($date === false || $date->format('Y-m-d H:i') !== $validity[1]) {
            $reasons[] = 'validity';
        } else {
            $fields['valid_until'] = $date->format(DATE_ATOM);
        }

        return $fields + ['confidence' => $reasons === [] ? '1' : '0', 'review_reasons' => $reasons];
    }

    private function onlyLine(string $text, string $label, string $value): ?array
    {
        $label = preg_quote($label, '/');
        if (preg_match_all("/^{$label}[ \t]*:[^\r\n]*\r?$/mi", $text) !== 1) {
            return null;
        }

        return preg_match("/^{$label}[ \t]*:[ \t]*{$value}[ \t]*\r?$/mi", $text, $match) ? $match : null;
    }
}
