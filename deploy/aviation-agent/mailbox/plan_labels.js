// Labels by deal and party; unmatched bulk mail is archived. Nothing is ever deleted.
const mail = $('Read Headers').item.json;
const labels = ['FI-Sorted'];
if ($json.deal_id) labels.push('FI-Deal-' + $json.deal_id);
if ($json.kind === 'buyer') labels.push('FI-Buyer');
if ($json.kind === 'supplier') labels.push('FI-Supplier');
if ($json.needs_review) labels.push('FI-Needs-Review');
const archive = !$json.deal_id && $json.kind === 'other' && !$json.needs_review && mail.bulk;
if (archive) labels.push('FI-Newsletter');
return {json: {id: mail.id, labels, archive}};
