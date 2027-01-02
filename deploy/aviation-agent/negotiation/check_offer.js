// Accept the extracted total only if the same number is written in the buyer's text; otherwise treat it as no offer.
// A purchase order goes to SQL as read, together with Gmail's check of the sender: every value must equal our quote there.
const mail = $('Prepare Text').item.json;
const pdf = Boolean($('Get Order PDF').item.json.data);
let offer = null, currency = null, order = null, failure = mail.failure === 'empty reply' && pdf ? null : mail.failure;
const choice = $json.choices?.[0];
if (!failure && choice?.finish_reason === 'stop' && choice.message?.content) {
  const found = JSON.parse(choice.message.content);
  const number = value => { const digits = String(value ?? '').replace(/[,\s]/g, ''); return /^\d{1,14}(\.\d{1,4})?$/.test(digits) ? digits : null; };
  const digits = number(found.offer_total);
  const written = mail.text.replace(/(\d)[,\s](?=\d{3}\b)/g, '$1');
  if (digits && new RegExp('(^|[^\\d.])' + digits.replace('.', '\\.') + '(?!\\.?\\d|k\\b)', 'i').test(written)) {
    offer = digits;
    currency = typeof found.currency === 'string' && /^[A-Za-z]{3}$/.test(found.currency) ? found.currency.toUpperCase() : null;
  }
  const po = typeof found.po_number === 'string' ? found.po_number.trim().slice(0, 160) : '';
  if (found.is_purchase_order === true && po && (pdf || mail.text.includes(po))) {
    order = {po_number: po, part_number: found.part_number, quantity: found.quantity, lines: found.order_lines,
      total: number(found.order_total), currency: found.order_currency, authenticated: mail.authenticated === true};
  }
} else if (!failure) {
  failure = 'offer extraction failed';
}
return {json: {gmail_id: mail.gmail_id, offer, currency, order, failure}};
