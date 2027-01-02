// Gmail metadata of a sent message -> what record_sent_rfq needs.
const header = name => ($json.payload?.headers ?? []).find(h => h.name.toLowerCase() === name)?.value ?? '';
return {json: {
  id: $json.id, subject: header('subject').slice(0, 500),
  recipients: [...new Set(header('to').toLowerCase().match(/[^\s<>",;]+@[^\s<>",;]+/g) ?? [])].join(','),
  sent: /^\d{10,14}$/.test($json.internalDate ?? '') ? new Date(Number($json.internalDate)).toISOString() : '',
}};
