<section class="card mt-4" id="shipping-checklist">
    <div class="card-body">
        <h2 class="h4">Shipping checklist</h2>
        @if ($errors->shipping->any())
            <ul class="alert alert-danger" role="alert">
                @foreach ($errors->shipping->all() as $error)
                    <li>{{ $error }}</li>
                @endforeach
            </ul>
        @endif
        @if ($deal->status === 'po_received')
            @if ($shippingIssues)
                <div class="alert alert-warning" role="status">
                    <strong>Shipment blocked</strong>
                    <ul class="mb-0">
                        @foreach ($shippingIssues as $issue)
                            <li>{{ $issue->issue }}</li>
                        @endforeach
                    </ul>
                </div>
            @else
                <p class="text-success">Checklist and documents approved. Record supplier acknowledgment and tracking to start shipping.</p>
            @endif
            <form method="POST" action="{{ route('panel.aviation-deals.shipping.checklist', $deal->id) }}">
                @csrf
                <div class="form-row">
                    @foreach (['ship_to' => 'Ship-to address', 'carrier' => 'Carrier', 'payment_reference' => 'Payment or approved terms reference'] as $field => $label)
                        <div class="form-group col-md-4">
                            <label for="shipping-{{ $field }}">{{ $label }}</label>
                            <input class="form-control" id="shipping-{{ $field }}" name="{{ $field }}" maxlength="160" required value="{{ $shipping?->{$field} }}">
                        </div>
                    @endforeach
                    <div class="form-group col-md-4">
                        <label for="shipping-incoterm">Incoterm</label>
                        <select class="form-control" id="shipping-incoterm" name="incoterm" required>
                            <option value="">Select Incoterm</option>
                            @foreach (['EXW','FCA','CPT','CIP','DAP','DPU','DDP','FAS','FOB','CFR','CIF'] as $term)
                                <option value="{{ $term }}" @selected($shipping?->incoterm === $term)>{{ $term }}</option>
                            @endforeach
                        </select>
                    </div>
                    <div class="form-group col-md-4">
                        <label for="shipping-payment">Payment status</label>
                        <select class="form-control" id="shipping-payment" name="payment_status" required>
                            <option value="">Select payment status</option>
                            <option value="cleared" @selected($shipping?->payment_status === 'cleared')>Cleared</option>
                            <option value="approved_terms" @selected($shipping?->payment_status === 'approved_terms')>Approved terms</option>
                        </select>
                    </div>
                </div>
                <label class="d-block"><input type="checkbox" name="verified" value="1" required> I verified the shipment details and payment evidence.</label>
                <button class="btn btn-outline-primary" type="submit">Approve shipping checklist</button>
            </form>
        @elseif ($shipping)
            <p>{{ $shipping->ship_to }} · {{ $shipping->carrier }} · {{ $shipping->incoterm }} · {{ str_replace('_', ' ', $shipping->payment_status) }} · {{ $shipping->payment_reference }}</p>
        @else
            <p class="text-muted">No structured checklist is recorded for this shipment.</p>
        @endif

        <h3 class="h5 mt-4">Document versions</h3>
        @if ($documents)
            <div class="table-responsive">
                <table class="table table-sm fi-rows">
                    <thead><tr><th scope="col">Document</th><th scope="col">Reference</th><th scope="col">Certificate part</th><th scope="col">Expiry</th><th scope="col">Review</th></tr></thead>
                    <tbody>
                    @foreach ($documents as $document)
                        <tr>
                            <td data-label="Document">{{ $document->type }} · {{ $document->version === null ? 'Legacy' : 'v'.$document->version }}</td>
                            <td data-label="Reference">
                                @if (str_starts_with($document->file_link, 'https://'))
                                    <a href="{{ $document->file_link }}" target="_blank" rel="noopener noreferrer">{{ $document->document_reference ?? 'Open document' }}</a>
                                @else
                                    {{ $document->document_reference ?? 'Document '.$document->id }}
                                @endif
                            </td>
                            <td data-label="Certificate part">{{ $document->certificate_part ?? '—' }}</td>
                            <td data-label="Expiry">{{ $document->expires_on ?? '—' }}</td>
                            <td data-label="Review">
                                {{ ucfirst($document->review_status) }}
                                @if ($document->reviewed_by)
                                    <small class="d-block">{{ $document->reviewed_by }} · {{ $document->reviewed_at }}</small>
                                @endif
                                @if ($document->review_status === 'pending' && $deal->status === 'po_received')
                                    <form method="POST" action="{{ route('panel.aviation-deals.shipping.documents.review', [$deal->id, $document->id]) }}">
                                        @csrf
                                        <label class="d-block"><input type="checkbox" name="verified" value="1" required> I inspected this version.</label>
                                        <button class="btn btn-outline-primary btn-sm" name="decision" value="approved">Approve</button>
                                        <button class="btn btn-outline-secondary btn-sm" name="decision" value="rejected">Reject</button>
                                    </form>
                                @endif
                            </td>
                        </tr>
                    @endforeach
                    </tbody>
                </table>
            </div>
        @else
            <p class="text-muted">No shipping documents recorded.</p>
        @endif
        @if ($deal->status === 'po_received')
            <form method="POST" action="{{ route('panel.aviation-deals.shipping.documents.store', $deal->id) }}">
                @csrf
                <div class="form-row">
                    <div class="form-group col-md-4">
                        <label for="shipping-document-type">Document type</label>
                        <select class="form-control" id="shipping-document-type" name="type" required>
                            @foreach (['8130-3','EASA Form 1','CoC','packing list','invoice'] as $type)
                                <option value="{{ $type }}">{{ $type === 'invoice' ? 'Commercial invoice' : $type }}</option>
                            @endforeach
                        </select>
                    </div>
                    @foreach (['version' => ['Version', 'number', 5, true], 'reference' => ['Document reference', 'text', 160, true], 'file_link' => ['HTTPS document link', 'url', 2048, true], 'certificate_part' => ['Part number on certificate', 'text', 100, false], 'expires_on' => ['Expiry date (UTC)', 'date', 10, false]] as $field => [$label, $inputType, $limit, $required])
                        <div class="form-group col-md-4">
                            <label for="shipping-doc-{{ $field }}">{{ $label }}</label>
                            <input class="form-control" id="shipping-doc-{{ $field }}" name="{{ $field }}" type="{{ $inputType }}" maxlength="{{ $limit }}" @if($field === 'version') min="1" max="10000" value="1" @endif @if($required) required @endif>
                        </div>
                    @endforeach
                </div>
                <button class="btn btn-outline-primary" type="submit">Submit document version</button>
            </form>
        @endif
    </div>
</section>
