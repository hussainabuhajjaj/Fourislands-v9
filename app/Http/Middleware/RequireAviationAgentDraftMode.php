<?php

namespace App\Http\Middleware;

use Closure;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Symfony\Component\HttpFoundation\Response;

final class RequireAviationAgentDraftMode
{
    public function handle(Request $request, Closure $next): Response
    {
        // Agent API calls create external drafts, so they run only in draft or send mode; paused and shadow fail closed.
        $mode = DB::connection('aviation')->selectOne('SELECT mode FROM aviation.agent_control()')?->mode;
        abort_unless(in_array($mode, ['draft', 'send'], true), 423, 'Aviation agents are '.($mode ?? 'paused').'.');

        return $next($request);
    }
}
