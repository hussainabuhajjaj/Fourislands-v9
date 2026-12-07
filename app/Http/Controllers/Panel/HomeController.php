<?php

namespace App\Http\Controllers\Panel;

use App\Models\Contact;
use App\Models\Product;
use App\Models\QuoteRequest;
use App\Models\Service;
use App\Models\User;
use Illuminate\Http\Request;
use App\Http\Controllers\Controller;

class HomeController extends Controller
{

    public function index()
    {
        $contacts_count = Contact::count();
        $product_Count = Product::count();
        $service_Count = Service::count();
        $users_count = User::count();
        $quotes_count = QuoteRequest::count();
        $pending_quotes = QuoteRequest::where('status', 'pending')->count();

        return view('panel.index', compact(
            'contacts_count', 'product_Count', 'service_Count', 'users_count',
            'quotes_count', 'pending_quotes'
        ));
    }
}
