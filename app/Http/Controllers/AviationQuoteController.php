<?php

namespace App\Http\Controllers;

use App\Services\Aviation\QuoteMarginCalculator;
use Illuminate\Database\QueryException;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Illuminate\Validation\ValidationException;
use InvalidArgumentException;

final class AviationQuoteController
{
    public function __invoke(Request $request, QuoteMarginCalculator $calculator): JsonResponse
    {
        $data = $request->validate([
            'deal_id' => 'required|integer:strict|min:1',
            'supplier_quote_id' => 'required|integer:strict|min:1',
            'request_key' => ['required', 'string', 'regex:/\A[A-Za-z0-9_-]{1,128}\z/'],
            'quote_currency' => ['required', 'string', 'regex:/\A[A-Z]{3}\z/'],
            'currency_places' => 'required|integer:strict|between:0,4',
            'exchange_rate_id' => 'nullable|integer:strict|min:1',
        ]);

        $db = DB::connection('aviation');
        $rateId = $data['exchange_rate_id'] ?? null;
        $existing = $db->selectOne('SELECT * FROM aviation.existing_customer_quote(?, ?)', [
            $data['deal_id'], $data['request_key'],
        ]);
        if ($existing !== null) {
            abort_unless(
                (int) $existing->supplier_quote_id === $data['supplier_quote_id']
                && $existing->currency === $data['quote_currency']
                && (int) $existing->currency_places === $data['currency_places']
                && ($existing->exchange_rate_id === null ? null : (int) $existing->exchange_rate_id) === $rateId,
                409,
                'Quote request key already belongs to a different request.'
            );

            return response()->json($existing);
        }

        $row = $db->selectOne('SELECT aviation.quote_margin_input(?, ?, ?, ?, ?) AS payload', [
            $data['deal_id'], $data['supplier_quote_id'], $data['quote_currency'], $data['currency_places'], $rateId,
        ]);
        if ($row?->payload === null) {
            throw ValidationException::withMessages(['quote' => 'Selected supplier quote or exchange rate requires review.']);
        }

        try {
            $calculation = $calculator->calculate(json_decode($row->payload, true, 512, JSON_THROW_ON_ERROR));
        } catch (InvalidArgumentException $exception) {
            throw ValidationException::withMessages(['quote' => $exception->getMessage()]);
        }

        try {
            $stored = $db->selectOne(
                'SELECT id, deal_id, version, status, currency, cost::text, price::text, margin::text,
                        supplier_quote_id, exchange_rate_id, margin_rule_id, scale(price) AS currency_places
                 FROM aviation.record_customer_quote(?, ?, ?, CAST(? AS jsonb))',
                [$data['deal_id'], $data['supplier_quote_id'], $data['request_key'], json_encode($calculation, JSON_THROW_ON_ERROR)]
            );
        } catch (QueryException $exception) {
            if ($exception->getCode() !== '22023') {
                throw $exception;
            }

            abort(409, 'The quote inputs changed while the draft was being prepared. Review before retrying.');
        }

        return response()->json($stored);
    }
}
