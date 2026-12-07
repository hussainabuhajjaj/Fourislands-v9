// Turn label names into Gmail label ids, one modify request per message.
const ids = new Map(($('Labels After Create').first().json.labels ?? []).map(label => [label.name, label.id]));
return $('Plan Labels').all().map(({json: plan}) => {
  const unknown = plan.labels.filter(name => !ids.has(name));
  if (unknown.length) throw new Error('Missing Gmail labels ' + unknown.join(', '));
  return {json: {id: plan.id, body: {addLabelIds: plan.labels.map(name => ids.get(name)), removeLabelIds: plan.archive ? ['INBOX'] : []}}};
});
