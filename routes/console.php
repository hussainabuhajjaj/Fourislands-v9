<?php

use App\Services\Aviation\InvoiceNinjaQuotes;
use App\Services\Aviation\QuoteMarginCalculator;
use Illuminate\Foundation\Inspiring;
use Illuminate\Support\Facades\Artisan;
use Illuminate\Support\Facades\DB;
use Illuminate\Validation\ValidationException;

/*
|--------------------------------------------------------------------------
| Console Routes
|--------------------------------------------------------------------------
|
| This file is where you may define all of your Closure based console
| commands. Each Closure is bound to a command instance allowing a
| simple approach to interacting with each command's IO methods.
|
*/

Artisan::command('inspire', function () {
    $this->comment(Inspiring::quote());
})->purpose('Display an inspiring quote');

Artisan::command('aviation:calculate-margin', function (QuoteMarginCalculator $calculator) {
    try {
        $input = json_decode(stream_get_contents(STDIN), true, 512, JSON_THROW_ON_ERROR);
        if (! is_array($input)) {
            throw new InvalidArgumentException('Provide a JSON quote input object on stdin.');
        }

        $this->output->writeln(json_encode($calculator->calculate($input), JSON_THROW_ON_ERROR));
    } catch (InvalidArgumentException|JsonException|ValidationException $exception) {
        fwrite(STDERR, $exception->getMessage().PHP_EOL);

        return self::FAILURE;
    }

    return self::SUCCESS;
})->purpose('Calculate a quote from approved aviation pricing inputs on stdin');

Artisan::command('aviation:check-invoice-ninja', function (InvoiceNinjaQuotes $invoiceNinja) {
    try {
        $invoiceNinja->checkQuoteAccess();
    } catch (InvalidArgumentException|RuntimeException $exception) {
        $this->error($exception->getMessage());

        return self::FAILURE;
    }

    $this->info('Invoice Ninja quote API read access verified.');

    return self::SUCCESS;
})->purpose('Verify Invoice Ninja quote API access without creating or changing records');

Artisan::command('aviation:check-database', function () {
    if (! in_array('pgsql', PDO::getAvailableDrivers(), true)) {
        $this->error('The PDO PostgreSQL driver is missing from this PHP runtime.');

        return self::FAILURE;
    }

    try {
        $status = DB::connection('aviation')->selectOne(<<<'SQL'
            SELECT current_user = 'aviation_quote' AS scoped_role,
                coalesce(has_function_privilege(to_regprocedure('aviation.existing_customer_quote(bigint,text)'), 'EXECUTE'), false)
                AND coalesce(has_function_privilege(to_regprocedure('aviation.claim_customer_quote_export(bigint)'), 'EXECUTE'), false)
                AND coalesce(has_function_privilege(to_regprocedure('aviation.claim_verified_buyer_po(bigint)'), 'EXECUTE'), false)
                AND coalesce(has_function_privilege(to_regprocedure('aviation.record_verified_supplier_quote(bigint,text,text,text,jsonb)'), 'EXECUTE'), false)
                    AS quote_functions,
                coalesce(has_table_privilege(to_regclass('public.workflow_entity'), 'SELECT'), false)
                    OR coalesce(has_table_privilege(to_regclass('aviation.customer_quotes'), 'UPDATE'), false)
                    AS broad_table_access
            SQL);
    } catch (\Illuminate\Database\QueryException) {
        $this->error('Laravel could not reach the configured aviation PostgreSQL connection.');

        return self::FAILURE;
    }

    if (! $status->scoped_role || ! $status->quote_functions || $status->broad_table_access) {
        $this->error('Check the aviation_quote role, quote migrations, and table privileges.');

        return self::FAILURE;
    }

    $this->info('Laravel can reach PostgreSQL with the scoped aviation quote role.');

    return self::SUCCESS;
})->purpose('Verify Laravel aviation database connectivity and scoped privileges');
