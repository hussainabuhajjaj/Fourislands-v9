<?php

namespace App\Http\Controllers;

use App\Services\Aviation\InvoiceNinjaQuotes;
use Brick\Math\BigDecimal;
use Illuminate\Database\ConnectionInterface;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;
use Illuminate\Http\Response;
use Illuminate\Support\Facades\DB;
use Illuminate\Validation\ValidationException;
use InvalidArgumentException;
use RuntimeException;

final class AviationQuoteExportController
{
    public function prepare(int $quote, InvoiceNinjaQuotes $ninja): JsonResponse
    {
        return $this->export($quote, $ninja, true);
    }

    public function document(int $quote, InvoiceNinjaQuotes $ninja): Response
    {
        return $this->export($quote, $ninja, false);
    }

    private function export(int $quote, InvoiceNinjaQuotes $ninja, bool $forGmail): JsonResponse|Response
    {
        $db = DB::connection('aviation');
        $row = $db->selectOne('SELECT * FROM aviation.customer_quote_export_input(?)', [$quote]);
        if ($row === null && $forGmail && $this->mapClient($db, $ninja, $quote)) {
            $row = $db->selectOne('SELECT * FROM aviation.customer_quote_export_input(?)', [$quote]);
        }
        if ($row === null) {
            throw ValidationException::withMessages(['quote' => 'Quote or approved Invoice Ninja client mapping requires review.']);
        }
        if ($forGmail && $row->gmail_draft_id !== null) {
            return response()->json(['quote_id' => $quote, 'gmail_draft_id' => $row->gmail_draft_id]);
        }

        $total = BigDecimal::of($row->price);
        try {
            $clientId = $this->resolveClient($db, $ninja, $row);
            if ($row->invoice_ninja_quote_id === null) {
                abort_if(
                    $db->selectOne('SELECT id FROM aviation.claim_customer_quote_export(?)', [$quote]) === null,
                    409,
                    'Invoice Ninja export is already claimed. Reconcile before retrying.'
                );
                $draft = $ninja->createDraft(
                    $clientId, $row->quote_number, $row->part_number, (int) $row->quantity, $total, $row->condition
                );
                abort_if($db->selectOne(
                    'SELECT aviation.record_customer_quote_export(?, ?) AS id', [$quote, $draft['quote_id']]
                )?->id === null, 409, 'Invoice Ninja quote reference requires reconciliation.');
            } else {
                $draft = $ninja->loadDraft($row->invoice_ninja_quote_id, $clientId, $row->quote_number, $total);
            }
            $pdf = $ninja->downloadPdf($draft['invitation_key']);
            if (! $forGmail) {
                return response($pdf, 200, [
                    'Content-Type' => 'application/pdf',
                    'Content-Disposition' => 'attachment; filename="'.$row->quote_number.'.pdf"',
                    'Cache-Control' => 'private, no-store',
                ]);
            }
            $signature = $db->selectOne('SELECT signature FROM aviation.agent_control()')?->signature;
            $payload = $ninja->gmailDraft(config('aviation.gmail_sender'), $row->buyer_email, $row->quote_number, $pdf, $signature, $row->part_number);
        } catch (InvalidArgumentException|RuntimeException $exception) {
            if ($exception instanceof \Symfony\Component\HttpKernel\Exception\HttpExceptionInterface
                || $exception instanceof \Illuminate\Database\QueryException) {
                throw $exception;
            }
            abort(502, 'Invoice Ninja export or PDF requires review. Reconcile any existing claim before retrying.');
        }

        abort_unless($db->selectOne(
            'SELECT aviation.claim_customer_quote_gmail(?) AS claimed', [$quote]
        )?->claimed === true, 409, 'Gmail draft creation is already claimed. Reconcile before retrying.');

        return response()->json(['quote_id' => $quote, 'gmail' => $payload]);
    }

    public function markSent(int $quote, InvoiceNinjaQuotes $ninja): JsonResponse
    {
        $db = DB::connection('aviation');
        $row = $db->selectOne('SELECT * FROM aviation.customer_quote_to_mark_sent(?)', [$quote]);
        abort_if($row === null, 409, 'This quote is not waiting to be marked as sent.');
        try {
            $ninja->markBuyerQuoteSent($row->invoice_ninja_quote_id, $row->client_id, $row->quote_number, BigDecimal::of($row->price));
        } catch (InvalidArgumentException|RuntimeException) {
            abort(502, 'Invoice Ninja did not mark the quote as sent.');
        }
        $db->selectOne('SELECT aviation.record_customer_quote_marked_sent(?) AS id', [$quote]);

        return response()->json(['quote_id' => $quote, 'sent' => true]);
    }

    // The buyer's first quote in a currency: the same client mapping the panel makes before its PDF.
    private function mapClient(ConnectionInterface $db, InvoiceNinjaQuotes $ninja, int $quote): bool
    {
        $target = $db->selectOne('SELECT * FROM aviation.approved_quote_target(?)', [$quote]);
        if ($target === null) {
            return false;
        }
        try {
            $currency = $ninja->currencyId($target->currency);
        } catch (InvalidArgumentException|RuntimeException) {
            abort(502, 'Invoice Ninja currency requires review.');
        }

        return $db->selectOne('SELECT aviation.map_panel_quote_client(?, ?, ?, ?) AS id', [
            $target->deal_id, $quote, null, $currency,
        ])?->id !== null;
    }

    private function resolveClient(ConnectionInterface $db, InvoiceNinjaQuotes $ninja, object $row): string
    {
        $clientId = $row->client_id;
        if ($clientId === null) {
            $clientId = $ninja->findClientId($row->buyer_email);
            if ($clientId === null) {
                abort_unless($db->selectOne(
                    'SELECT aviation.claim_invoice_ninja_client(?, ?) AS claimed', [$row->buyer_id, $row->currency]
                )?->claimed === true, 409, 'Client creation already claimed. Reconcile before retrying.');
                $clientId = $ninja->createClient((int) $row->buyer_id, $row->buyer_company, $row->buyer_email, $row->currency_id);
            }
            $ninja->verifyClient($clientId, $row->buyer_email, $row->currency_id);
            abort_if($db->selectOne('SELECT aviation.record_invoice_ninja_client(?, ?, ?) AS id', [
                $row->buyer_id, $row->currency, $clientId,
            ])?->id === null, 409, 'Invoice Ninja client reference requires reconciliation.');
        } else {
            $ninja->verifyClient($clientId, $row->buyer_email, $row->currency_id);
        }

        return $clientId;
    }

    public function recordDraft(Request $request, int $quote): JsonResponse
    {
        $data = $request->validate([
            'gmail_draft_id' => ['required', 'string', 'regex:/\A[A-Za-z0-9_-]{1,128}\z/'],
        ]);
        $row = DB::connection('aviation')->selectOne(
            'SELECT aviation.record_customer_quote_gmail(?, ?) AS id', [$quote, $data['gmail_draft_id']]
        );
        abort_if($row?->id === null, 409, 'Gmail draft reference requires reconciliation.');

        return response()->json(['quote_id' => $quote, 'gmail_draft_id' => $data['gmail_draft_id']]);
    }
}
