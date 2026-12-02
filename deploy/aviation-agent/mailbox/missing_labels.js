// One item per label that does not exist yet; an empty item keeps the flow going when none are missing.
const existing = new Set(($('Existing Labels').first().json.labels ?? []).map(label => label.name));
const needed = [...new Set($('Plan Labels').all().flatMap(item => item.json.labels))];
const missing = needed.filter(name => !existing.has(name));
return missing.length ? missing.map(name => ({json: {name}})) : [{json: {name: null}}];
