<?php

use App\Http\Controllers\AviationQuoteController;
use App\Http\Controllers\AviationQuoteExportController;
use App\Http\Controllers\AviationSupplierQuoteController;
use App\Http\Controllers\AviationSupplierRfqController;
use App\Services\Aviation\InvoiceNinjaQuotes;
use App\Services\Aviation\QuoteMarginCalculator;
use App\Services\Aviation\SupplierQuoteParser;
use App\Services\Aviation\SupplierRfqVendor;
use Illuminate\Contracts\Console\Kernel;
use Illuminate\Http\Client\Request as Outbound;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Http;
use Illuminate\Validation\ValidationException;
use Symfony\Component\HttpKernel\Exception\HttpExceptionInterface;

if (PHP_SAPI !== 'cli' || $argc !== 2 || ! preg_match('#^/tmp/fourislands-intake-qa\.[A-Za-z0-9]+$#D', $argv[1])
    || ! file_exists($argv[1].'/.s.PGSQL.5432')) {
    fwrite(STDERR, "Use the isolated staging runner.\n");
    exit(1);
}

$root = dirname(__DIR__, 3);
putenv('APP_CONFIG_CACHE='.$argv[1].'/unused-config.php');
require $root.'/vendor/autoload.php';
$app = require $root.'/bootstrap/app.php';
$app->make(Kernel::class)->bootstrap();

$origin = 'https://invoice.example.test';
$gmail = 'https://gmail.example.test/gmail/v1/users/me/drafts';
$buyer = 'linked-buyer@example.test';
$supplier = 'linked-supplier@example.test';
$pdf = "%PDF-1.7\nlinked staging fixture\n";
config([
    'database.connections.aviation' => [
        'driver' => 'pgsql', 'host' => $argv[1], 'port' => 5432, 'database' => 'postgres',
        'username' => 'postgres', 'password' => '', 'sslmode' => 'disable',
    ],
    'aviation.invoice_ninja_origin' => $origin,
    'aviation.invoice_ninja_token' => 'staging-fixture-only',
    'aviation.gmail_sender' => 'staging@example.test',
]);

function check(bool $condition, string $step): void
{
    if (! $condition) {
        throw new RuntimeException($step);
    }
}

function fixtureRequest(array $body): Request
{
    return Request::create('/fixture', 'POST', [], [], [], ['CONTENT_TYPE' => 'application/json'],
        json_encode($body, JSON_THROW_ON_ERROR));
}

Http::preventStrayRequests();
$db = DB::connection('aviation');
$ninja = $app->make(InvoiceNinjaQuotes::class);
$draftController = $app->make(AviationQuoteExportController::class);
$rfqController = $app->make(AviationSupplierRfqController::class);
$reviewer = 'admin:7';
$value = fn (string $sql, array $params = []) => $db->selectOne($sql, $params)?->value;

check($value("SELECT status AS value FROM aviation.deals WHERE source='test' AND source_request_id='quote-margin-inputs'") === 'delivered',
    'The earlier fixture must remain delivered.');
check($value("SELECT count(*) AS value FROM aviation.deals WHERE source='gmail' AND source_request_id='linked-parts-wanted'") === 0,
    'The linked intake already exists in the source snapshot.');

$final = $db->transaction(function () use ($app, $db, $value, $ninja, $draftController, $rfqController, $reviewer, $origin, $gmail, $buyer, $supplier, $pdf) {
    $classification = json_encode([
        'category' => 'buy_request', 'confidence' => 1, 'language' => 'en', 'aog' => false,
        'parts' => [['part_number' => 'QA-LINK-123', 'quantity' => 2, 'condition' => 'NE', 'certs_required' => ['CoC']]],
    ], JSON_THROW_ON_ERROR);
    $intake = fn () => $value("SELECT aviation.record_intake('gmail', ?, ?, ?, CAST(? AS jsonb)) AS value",
        ['linked-parts-wanted', 'linked-buyer-thread', $buyer, $classification]);
    $first = $intake();
    $received = json_decode($first, true, flags: JSON_THROW_ON_ERROR);
    check($received['review'] === false && count($received['deal_ids']) === 1 && $intake() === $first, 'Intake replay changed result.');
    $deal = (int) $received['deal_ids'][0];
    $buyerId = $value('SELECT buyer_id AS value FROM aviation.deals WHERE id=?', [$deal]);
    $listing = $value('SELECT aviation.record_deal_supplier_listing(?, ?, ?, ?, ?, ?) AS value',
        [$deal, 'Linked Fixture Supplier', $supplier, 'QA-LINK-123', 'NE', 2]);
    $approve = fn () => $value('SELECT aviation.approve_deal_supplier_listing(?, ?, ?) AS value', [$deal, $listing, $reviewer]);
    $rfq = (int) $approve();
    check($rfq > 0 && (int) $approve() === $rfq, 'Supplier listing approval did not retain RFQ ID.');

    $quoteNumber = "FI-$deal-V1";
    $quoteData = [
        'id' => 'fixtureNewBuyerQuote', 'client_id' => 'fixtureLinkedClient', 'number' => $quoteNumber,
        'amount' => '125.00', 'status_id' => 1, 'invitations' => [['key' => 'fixtureLinkedPdf']],
    ];
    $pdfAttempts = 0;
    Http::fake([
        "$origin/api/v1/vendors?*" => Http::response(['data' => []]),
        "$origin/api/v1/vendors" => function (Outbound $request) use ($supplier) {
            check($request->method() === 'POST' && $request['contacts'] === [['email' => $supplier, 'send_email' => false]], 'Vendor payload mismatch.');
            return Http::response(['data' => ['id' => 'fixtureLinkedVendor']]);
        },
        "$origin/api/v1/vendors/fixtureLinkedVendor" => Http::response(['data' => [
            'id' => 'fixtureLinkedVendor', 'is_deleted' => false, 'archived_at' => 0, 'contacts' => [['email' => $supplier]],
        ]]),
        "$origin/api/v1/rfqs" => function (Outbound $request) use ($rfq, $buyer) {
            check($request->method() === 'POST' && $request['status_id'] === 1 && $request['number'] === "FI-RFQ-$rfq"
                && $request['vendor_id'] === 'fixtureLinkedVendor' && $request['line_items'][0]['quantity'] === 2
                && ! str_contains($request->body(), $buyer), 'RFQ draft payload mismatch.');
            return Http::response(['data' => ['id' => 'fixtureLinkedRFQ', 'vendor_id' => 'fixtureLinkedVendor', 'number' => "FI-RFQ-$rfq", 'status_id' => 1]]);
        },
        "$origin/api/v1/rfqs/fixtureLinkedRFQ" => Http::response(['data' => [
            'id' => 'fixtureLinkedRFQ', 'vendor_id' => 'fixtureLinkedVendor', 'number' => "FI-RFQ-$rfq", 'status_id' => 2,
        ]]),
        "$origin/api/v1/clients/fixtureLinkedClient" => Http::response(['data' => [
            'id' => 'fixtureLinkedClient', 'is_deleted' => false, 'archived_at' => 0,
            'settings' => ['currency_id' => '1'], 'contacts' => [['email' => $buyer]],
        ]]),
        "$origin/api/v1/quotes" => function (Outbound $request) use ($quoteData) {
            check($request->method() === 'POST' && $request['number'] === $quoteData['number']
                && $request['line_items'][0]['cost'] === '125.00', 'Buyer quote amount mismatch.');
            return Http::response(['data' => $quoteData]);
        },
        "$origin/api/v1/quotes/fixtureNewBuyerQuote" => Http::response(['data' => $quoteData]),
        "$origin/api/v1/quote/fixtureLinkedPdf/download" => function () use (&$pdfAttempts, $pdf) {
            return ++$pdfAttempts === 1 ? Http::response('', 503) : Http::response($pdf, 200, ['Content-Type' => 'application/pdf']);
        },
        $gmail => function (Outbound $request) use ($pdf, $buyer, $quoteNumber) {
            $mime = base64_decode(strtr($request['message']['raw'], '-_', '+/'), true);
            check($request->method() === 'POST' && is_string($mime) && str_contains($mime, "To: $buyer")
                && str_contains($mime, "filename=$quoteNumber.pdf") && str_contains($mime, base64_encode($pdf)),
                'Buyer Gmail draft did not carry the matching PDF.');
            return Http::response(['id' => 'r-linked-buyer-quote']);
        },
    ]);

    $exportRfq = fn () => $rfqController(fixtureRequest(['deal_id' => $deal]), $rfq, $ninja, $app->make(SupplierRfqVendor::class))->getData();
    check($exportRfq()->invoice_ninja_rfq_id === 'fixtureLinkedRFQ' && $exportRfq()->invoice_ninja_rfq_id === 'fixtureLinkedRFQ',
        'RFQ export replay changed the draft.');
    // The fixture supplies evidence of sending so an inbound reply can be observed without sending anything.
    check($ninja->supplierRfqWasSent('fixtureLinkedRFQ', 'fixtureLinkedVendor', "FI-RFQ-$rfq"), 'Fixture RFQ send evidence did not match.');
    check((int) $value('SELECT aviation.sync_panel_sent_rfq(?, ?, ?, ?) AS value',
        [$deal, $rfq, 'fixtureLinkedRFQ', $reviewer]) === $rfq, 'Could not record the simulated RFQ send status.');
    $offerInput = [
        'rfq_id' => $rfq, 'gmail_id' => 'linked-supplier-offer', 'thread_id' => 'linked-supplier-thread', 'sender' => $supplier,
        'reply_text' => "Unit price: USD 50.00\nCondition: NE\nCertificates: CoC\nMOQ: 1\nValid until UTC: ".gmdate('Y-m-d H:i', time() + 86400),
    ];
    $recordOffer = fn (array $input) => ($app->make(AviationSupplierQuoteController::class))(
        fixtureRequest($input), $app->make(SupplierQuoteParser::class))->getData();
    try {
        $recordOffer([...$offerInput, 'sender' => 'wrong@example.test']);
        throw new RuntimeException('Unexpected supplier was accepted.');
    } catch (ValidationException) {
    }
    $offer = $recordOffer($offerInput);
    check($offer->needs_review === false && $recordOffer($offerInput)->quote_id === $offer->quote_id, 'Verified offer replay changed the offer.');

    $db->insert("INSERT INTO aviation.margin_rules (buyer_id, currency, margin_rate, approved) VALUES (?, 'USD', 0.20, true)", [$buyerId]);
    $pricing = [
        'deal_id' => $deal, 'supplier_quote_id' => (int) $offer->quote_id, 'request_key' => 'linked-price-v1',
        'quote_currency' => 'USD', 'currency_places' => 2,
    ];
    $price = fn () => ($app->make(AviationQuoteController::class))(fixtureRequest($pricing), $app->make(QuoteMarginCalculator::class))->getData();
    $priced = $price();
    $quote = (int) $priced->id;
    check($priced->price === '125.00' && (int) $priced->version === 1 && (int) $price()->id === $quote, 'Price or replay mismatch.');
    check((int) $value('SELECT aviation.approve_panel_buyer_quote(?, ?, ?) AS value', [$deal, $quote, $reviewer]) === $quote, 'Quote approval failed.');
    check($value('SELECT aviation.map_panel_quote_client(?, ?, ?, ?) AS value', [$deal, $quote, 'fixtureLinkedClient', '1']) === $buyerId,
        'Buyer client mapping failed.');

    try {
        $draftController->prepare($quote, $ninja);
        throw new RuntimeException('Expected the first PDF request to fail.');
    } catch (HttpExceptionInterface $failure) {
        check($failure->getStatusCode() === 502, 'Unexpected failure during PDF retry test.');
    }
    $payload = $draftController->prepare($quote, $ninja)->getData(true);
    $draftId = Http::post($gmail, $payload['gmail'])->json('id');
    $recordDraft = fn () => $draftController->recordDraft(fixtureRequest(['gmail_draft_id' => $draftId]), $quote)->getData()->gmail_draft_id;
    check($recordDraft() === $draftId && $recordDraft() === $draftId, 'Draft recording was not replay-safe.');
    $replay = $draftController->prepare($quote, $ninja)->getData(true);
    check($replay === ['quote_id' => $quote, 'gmail_draft_id' => $draftId], 'Completed replay tried to create Gmail payload.');
    foreach (["$origin/api/v1/vendors", "$origin/api/v1/rfqs", "$origin/api/v1/quotes", $gmail] as $endpoint) {
        check(Http::recorded(fn (Outbound $request) => $request->method() === 'POST' && $request->url() === $endpoint)->count() === 1,
            'Duplicate or missing external write to '.$endpoint);
    }
    check($pdfAttempts === 2, 'Expected one failed PDF request and one retry.');

    return [$deal, $rfq, (int) $offer->quote_id, $quote];
});

$row = $db->selectOne(<<<'SQL'
    SELECT d.id AS deal_id, d.status, buyer.id AS buyer_id, supplier.id AS supplier_id,
           r.id AS rfq_id, r.invoice_ninja_rfq_id, r.invoice_ninja_vendor_id, o.id AS supplier_offer_id,
           wanted.gmail_id AS intake_email_id, wanted.thread_id AS buyer_thread,
           reply.gmail_id AS offer_email_id, reply.thread_id AS supplier_thread,
           q.id AS quote_id, q.version, q.price::text, q.invoice_ninja_quote_id, q.gmail_draft_id,
           mapping.client_id, approval.id AS approval_id
    FROM aviation.deals d
    JOIN aviation.contacts buyer ON buyer.id=d.buyer_id AND buyer.type='buyer'
    JOIN aviation.rfqs r ON r.deal_id=d.id
    JOIN aviation.contacts supplier ON supplier.id=r.supplier_id AND supplier.type='supplier'
    JOIN aviation.supplier_quotes o ON o.rfq_id=r.id
    JOIN aviation.email_messages wanted ON wanted.deal_id=d.id AND wanted.gmail_id=d.source_request_id
        AND wanted.thread_id=d.gmail_thread_id
    JOIN aviation.email_messages reply ON reply.gmail_id=o.raw_email_id AND reply.deal_id=d.id
    JOIN aviation.customer_quotes q ON q.deal_id=d.id AND q.supplier_quote_id=o.id
    JOIN aviation.invoice_ninja_clients mapping ON mapping.buyer_id=d.buyer_id AND mapping.currency=q.currency
    JOIN aviation.approvals approval ON approval.deal_id=d.id AND approval.gmail_draft_id=q.gmail_draft_id
    WHERE d.id=? AND r.id=? AND o.id=? AND q.id=?
    SQL, $final);
check($row !== null && $row->buyer_thread === 'linked-buyer-thread' && $row->supplier_thread === 'linked-supplier-thread'
    && $row->status === 'quotes_received' && $row->gmail_draft_id === 'r-linked-buyer-quote', 'Persisted deal relationships failed verification.');
foreach (['rfqs', 'customer_quotes'] as $table) {
    check($value("SELECT count(*) AS value FROM aviation.$table WHERE deal_id=?", [$row->deal_id]) === 1, 'Unexpected duplicate '.$table);
}
check($value('SELECT count(*) AS value FROM aviation.supplier_quotes WHERE rfq_id=?', [$row->rfq_id]) === 1, 'Unexpected duplicate supplier offer.');
check($value("SELECT count(*) AS value FROM aviation.deals WHERE source='gmail' AND source_request_id='linked-parts-wanted'") === 1, 'Unexpected duplicate intake.');
echo json_encode($row, JSON_PRETTY_PRINT | JSON_THROW_ON_ERROR), PHP_EOL;
