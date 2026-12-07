<?php

namespace App\Http\Middleware;

use Closure;
use Illuminate\Http\Request;
use Symfony\Component\HttpFoundation\Response;

final class AuthenticateAviationQuote
{
    public function handle(Request $request, Closure $next): Response
    {
        $expected = config('aviation.quote_token_sha256');
        abort_unless(is_string($expected) && preg_match('/\A[0-9a-f]{64}\z/', $expected), 404);
        $token = $request->bearerToken();
        abort_unless(is_string($token) && hash_equals($expected, hash('sha256', $token)), 401);

        return $next($request);
    }
}
