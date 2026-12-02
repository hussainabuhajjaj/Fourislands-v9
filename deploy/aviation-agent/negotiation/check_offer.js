// Accept the extracted total only if the same number is written in the buyer's text; otherwise treat it as no offer.
const mail = $('Prepare Text').item.json;
let offer = null, currency = null, failure = mail.failure;
const choice = $json.choices?.[0];
if (!failure && choice?.finish_reason === 'stop' && choice.message?.content) {
  const found = JSON.parse(choice.message.content);
  const digits = String(found.offer_total ?? '').replace(/[,\s]/g, '');
  const written = mail.text.replace(/(\d)[,\s](?=\d{3}\b)/g, '$1');
  if (/^\d{1,14}(\.\d{1,4})?$/.test(digits) && new RegExp('(^|[^\\d.])' + digits.replace('.', '\\.') + '(?!\\.?\\d)').test(written)) {
    offer = digits;
    currency = typeof found.currency === 'string' && /^[A-Za-z]{3}$/.test(found.currency) ? found.currency.toUpperCase() : null;
  }
} else if (!failure && mail.text) {
  failure = 'offer extraction failed';
}
return {json: {gmail_id: mail.gmail_id, offer, currency, failure}};
