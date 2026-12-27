<?php

use App\Http\Controllers\AviationQuoteController;
use App\Http\Controllers\AviationQuoteExportController;
use App\Http\Controllers\AviationPurchaseOrderController;
use App\Http\Controllers\AviationSupplierQuoteController;
use App\Http\Controllers\AviationSupplierRfqController;
use App\Http\Controllers\AviationSupplierPurchaseController;
use App\Http\Middleware\AuthenticateAviationQuote;
use App\Http\Middleware\RequireAviationAgentDraftMode;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\Route;

/*
|--------------------------------------------------------------------------
| API Routes
|--------------------------------------------------------------------------
|
| Here is where you can register API routes for your application. These
| routes are loaded by the RouteServiceProvider within a group which
| is assigned the "api" middleware group. Enjoy building your API!
|
*/

Route::middleware('auth:sanctum')->get('/user', function (Request $request) {
    return $request->user();
});

Route::post('/aviation/purchase-orders/{purchaseOrder}/convert', AviationPurchaseOrderController::class)
    ->whereNumber('purchaseOrder')->middleware([AuthenticateAviationQuote::class, RequireAviationAgentDraftMode::class, 'throttle:30,1']);

Route::post('/aviation/supplier-purchases/{supplierPurchase}/export', AviationSupplierPurchaseController::class)
    ->whereNumber('supplierPurchase')->middleware([AuthenticateAviationQuote::class, RequireAviationAgentDraftMode::class, 'throttle:30,1']);

Route::post('/aviation/supplier-purchases/{supplierPurchase}/issue', [AviationSupplierPurchaseController::class, 'issue'])
    ->whereNumber('supplierPurchase')->middleware([AuthenticateAviationQuote::class, RequireAviationAgentDraftMode::class, 'throttle:30,1']);

Route::post('/aviation/supplier-rfqs/{supplierRfq}/export', AviationSupplierRfqController::class)
    ->whereNumber('supplierRfq')->middleware([AuthenticateAviationQuote::class, RequireAviationAgentDraftMode::class, 'throttle:30,1']);

Route::post('/aviation/supplier-quotes', AviationSupplierQuoteController::class)
    ->middleware([AuthenticateAviationQuote::class, RequireAviationAgentDraftMode::class, 'throttle:30,1']);

Route::prefix('/aviation/quotes')->middleware([AuthenticateAviationQuote::class, RequireAviationAgentDraftMode::class, 'throttle:30,1'])->group(function () {
    Route::post('/', AviationQuoteController::class);
    Route::post('/{quote}/export', [AviationQuoteExportController::class, 'prepare'])->whereNumber('quote');
    Route::post('/{quote}/mark-sent', [AviationQuoteExportController::class, 'markSent'])->whereNumber('quote');
    Route::post('/{quote}/gmail-draft', [AviationQuoteExportController::class, 'recordDraft'])->whereNumber('quote');
});
