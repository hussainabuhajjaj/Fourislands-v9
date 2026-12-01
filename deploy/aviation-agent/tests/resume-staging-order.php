<?php

use App\Http\Controllers\AviationPurchaseOrderController;
use App\Http\Controllers\AviationSupplierPurchaseController;
use App\Services\Aviation\InvoiceNinjaQuotes;
use Brick\Math\BigDecimal;
use Illuminate\Contracts\Console\Kernel;
use Illuminate\Http\Client\Request;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Http;

if (PHP_SAPI !== 'cli' || $argc !== 2 || ! preg_match('#^/tmp/fourislands-order-qa\.[A-Za-z0-9]+$#D', $argv[1])
    || ! file_exists($argv[1].'/.s.PGSQL.5432')) {
    fwrite(STDERR, "Run this fixture through resume-staging-order.sh.\n");
    exit(1);
}

$require = static function (bool $passed, string $message): void {
    if (! $passed) {
        throw new RuntimeException($message);
    }
};

$root = dirname(__DIR__, 3);
putenv('APP_CONFIG_CACHE='.$argv[1].'/unused-config.php');
require $root.'/vendor/autoload.php';
$app = require $root.'/bootstrap/app.php';
$app->make(Kernel::class)->bootstrap();
$origin = 'https://invoice.example.test';
config([
    'database.connections.aviation' => [
        'driver' => 'pgsql', 'host' => $argv[1], 'port' => 5432, 'database' => 'postgres',
        'username' => 'postgres', 'password' => '', 'sslmode' => 'disable',
    ],
    'aviation.invoice_ninja_origin' => $origin,
    'aviation.invoice_ninja_token' => 'staging-fixture-only',
]);

Http::preventStrayRequests();
$db = DB::connection('aviation');
$row = $db->selectOne(<<<'SQL'
    SELECT d.id AS deal_id, d.qty, d.status, q.id AS quote_id, q.version, q.price::text,
           q.invoice_ninja_quote_id, q.gmail_draft_id, c.client_id, o.price::text AS unit_cost
    FROM aviation.deals d
    JOIN aviation.customer_quotes q ON q.deal_id=d.id
    JOIN aviation.invoice_ninja_clients c ON c.buyer_id=d.buyer_id AND c.currency=q.currency
    JOIN aviation.supplier_quotes o ON o.id=q.supplier_quote_id
    WHERE d.source='test' AND d.source_request_id='quote-margin-inputs' AND q.version=1
    SQL);
$require($row !== null && $row->status === 'quotes_received'
    && $row->invoice_ninja_quote_id === 'fixtureQuote' && $row->gmail_draft_id === 'r-staged-fourislands',
    'Expected the persisted staging quote and its Gmail draft.');
$deal = (int) $row->deal_id;
$quote = (int) $row->quote_id;
$externalQuote = $row->invoice_ninja_quote_id;
$reviewer = 'admin:7';
$newInvoice = 'fixtureLinkedInvoice';
$newPurchase = 'fixtureLinkedSupplierPO';
Http::fake([
    "$origin/api/v1/quotes/$externalQuote" => Http::response(['data' => [
        'id' => $externalQuote, 'client_id' => $row->client_id, 'number' => "FI-$deal-V$row->version",
        'amount' => $row->price, 'status_id' => 3,
    ]]),
    "$origin/api/v1/quotes/$externalQuote/convert_to_invoice" => Http::response(['data' => [
        'id' => $newInvoice, 'client_id' => $row->client_id, 'amount' => $row->price,
    ]]),
    "$origin/api/v1/purchase_orders" => function (Request $request) use ($row, $newPurchase, $require) {
        $item = $request['line_items'][0];
        $require($request->method() === 'POST' && $request['vendor_id'] === 'fixtureVendor'
            && $request['currency_id'] === '2' && $item['quantity'] === (int) $row->qty
            && BigDecimal::of($item['cost'])->isEqualTo(BigDecimal::of($row->unit_cost)),
            'Supplier PO fields did not match the persisted offer.');
        return Http::response(['data' => [
            'id' => $newPurchase, 'vendor_id' => $request['vendor_id'], 'number' => $request['number'],
            'currency_id' => $request['currency_id'], 'status_id' => 1,
            'amount' => (string) BigDecimal::of($row->unit_cost)->multipliedBy($row->qty),
        ]]);
    },
]);

$ninja = $app->make(InvoiceNinjaQuotes::class);
$invokeInvoice = $app->make(AviationPurchaseOrderController::class);
$invokePurchase = $app->make(AviationSupplierPurchaseController::class);
$db->transaction(function () use ($db, $require, $ninja, $invokeInvoice, $invokePurchase, $row, $deal, $quote, $externalQuote, $reviewer, $newInvoice, $newPurchase) {
    $require($ninja->buyerQuoteWasSent($externalQuote, $row->client_id, "FI-$deal-V$row->version", BigDecimal::of($row->price)),
        'Invoice Ninja fixture did not confirm the expected quote.');
    $require((int) $db->selectOne('SELECT aviation.mark_panel_quote_sent(?, ?, ?, ?) AS id', [$deal, $quote, $externalQuote, $reviewer])->id === $quote,
        'Could not record verified quote delivery.');
    $recordBuyerPo = fn () => $db->selectOne('SELECT aviation.record_panel_buyer_po(?, ?, ?, ?, ?) AS id',
        [$deal, $quote, 'QA-LINKED-PO', 'qa-linked-buyer-mail', $reviewer])->id;
    $po = $recordBuyerPo();
    $require($po !== null && $recordBuyerPo() === $po, 'Buyer PO was not replay-safe.');
    for ($attempt = 0; $attempt < 2; $attempt++) {
        $require($invokeInvoice((int) $po, $ninja)->getData()->invoice_ninja_invoice_id === $newInvoice,
            'Buyer invoice ID changed on replay.');
    }
    $order = $db->selectOne('SELECT * FROM aviation.panel_deal_orders(?)', [$deal]);
    $purchase = (int) $order->supplier_purchase_id;
    $require($purchase > 0 && $order->invoice_id === $newInvoice, 'Buyer invoice or linked supplier purchase is missing.');
    $require((int) $db->selectOne('SELECT aviation.approve_panel_supplier_purchase(?, ?, ?, ?, ?) AS id',
        [$deal, $purchase, 'fixtureVendor', '2', $reviewer])->id === $purchase, 'Supplier PO approval failed.');
    for ($attempt = 0; $attempt < 2; $attempt++) {
        $require($invokePurchase($purchase, $ninja)->getData()->invoice_ninja_purchase_order_id === $newPurchase,
            'Supplier PO draft ID changed on replay.');
    }
    $fulfill = fn (array $fields) => $db->selectOne('SELECT aviation.save_panel_fulfillment(?, CAST(? AS jsonb), ?) AS id',
        [$deal, json_encode($fields, JSON_THROW_ON_ERROR), $reviewer])->id;
    $status = fn () => $db->selectOne('SELECT status FROM aviation.panel_deals(?)', [$deal])->status;
    $shipment = ['shipment_reference' => 'QA-FIXTURE-TRACKING'];
    $require($fulfill($shipment) === null && $status() === 'po_received', 'Shipment bypassed supplier acknowledgment.');
    $shipment['acknowledgment'] = 'QA-FIXTURE-ACK';
    $require((int) $fulfill($shipment) === $deal && $status() === 'shipping', 'Shipment handoff failed.');
    $shipment['delivery_reference'] = 'QA-FIXTURE-POD';
    $require((int) $fulfill($shipment) === $deal && $status() === 'delivered', 'Delivery handoff failed.');
    Http::assertSentCount(4);
});
