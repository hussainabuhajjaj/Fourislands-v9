<?php

namespace App\Http\Controllers;

use App\Services\Aviation\SupplierQuoteParser;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Illuminate\Validation\ValidationException;

final class AviationSupplierQuoteController
{
    public function __invoke(Request $request, SupplierQuoteParser $parser): JsonResponse
    {
        $messageId = ['required', 'string', 'regex:/\A[A-Za-z0-9_-]{1,128}\z/'];
        $data = $request->validate([
            'rfq_id' => 'required|integer:strict|min:1',
            'gmail_id' => $messageId,
            'thread_id' => $messageId,
            'sender' => 'required|email:rfc|max:254',
            'reply_text' => 'required|string|max:16000',
        ]);

        $parsed = $parser->parse($data['reply_text']);
        $quote = DB::connection('aviation')->selectOne(
            'SELECT * FROM aviation.record_verified_supplier_quote(?, ?, ?, ?, CAST(? AS jsonb))',
            [$data['rfq_id'], $data['gmail_id'], $data['thread_id'], $data['sender'], json_encode($parsed, JSON_THROW_ON_ERROR)]
        );
        if ($quote === null) {
            throw ValidationException::withMessages(['quote' => 'The verified reply does not match an eligible supplier RFQ.']);
        }

        return response()->json($quote);
    }
}
