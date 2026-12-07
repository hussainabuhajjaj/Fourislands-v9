<?php

return [
    'quote_token_sha256' => env('AVIATION_QUOTE_TOKEN_SHA256', ''),
    'invoice_ninja_origin' => env('AVIATION_INVOICE_NINJA_ORIGIN', 'https://new.fourislands.net'),
    'invoice_ninja_token' => env('AVIATION_INVOICE_NINJA_TOKEN', ''),
    'gmail_sender' => env('AVIATION_GMAIL_SENDER', 'fourislands@fourislands.net'),
    'gmail_draft_webhook_token' => env('AVIATION_GMAIL_DRAFT_WEBHOOK_TOKEN'),
    'n8n_url' => env('AVIATION_N8N_URL', 'https://n8n.fourislands.net'),
    'gmail_draft_webhook_url' => env('AVIATION_GMAIL_DRAFT_WEBHOOK_URL', 'https://n8n.fourislands.net/webhook/aviation-buyer-quote-draft'),
];
