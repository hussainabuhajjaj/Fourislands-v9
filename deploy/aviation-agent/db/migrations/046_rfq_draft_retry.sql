-- An RFQ the agent claimed but never drafted (Invoice Ninja, PDF or Gmail failed) is retried (decided 7 December 2026):
-- after 30 minutes without a draft the claim lapses and the 5-minute run takes it again, at most 3 attempts in all.
-- After that it waits for a person, as before. RFQs already stuck before this change also wait for a person.
ALTER TABLE aviation.rfqs ADD COLUMN draft_attempts integer NOT NULL DEFAULT 0;
UPDATE aviation.rfqs SET draft_attempts = 3 WHERE draft_claimed_at IS NOT NULL AND gmail_draft_id IS NULL;

-- Each function keeps its live body with only these checks changed; every edit must match exactly once.
DO $migration$
DECLARE
    edits constant text[][] := ARRAY[
        ['aviation.approved_rfqs_awaiting_draft(integer)',
         'r.draft_claimed_at IS NULL AND r.gmail_draft_id IS NULL',
         '(r.draft_claimed_at IS NULL OR (r.draft_claimed_at < now() - interval ''30 minutes'' AND r.draft_attempts < 3))'
             || ' AND r.gmail_draft_id IS NULL'],
        ['aviation.prepare_supplier_rfqs(bigint,integer,text,bigint[])',
         'INSERT INTO rfqs AS existing (deal_id, supplier_id, draft_claimed_at)',
         'INSERT INTO rfqs AS existing (deal_id, supplier_id, draft_claimed_at, draft_attempts)'],
        ['aviation.prepare_supplier_rfqs(bigint,integer,text,bigint[])',
         'SELECT d.id, s.supplier_id, now()', 'SELECT d.id, s.supplier_id, now(), 1'],
        ['aviation.prepare_supplier_rfqs(bigint,integer,text,bigint[])',
         'DO UPDATE SET draft_claimed_at = excluded.draft_claimed_at',
         'DO UPDATE SET draft_claimed_at = excluded.draft_claimed_at, draft_attempts = existing.draft_attempts + 1'],
        ['aviation.prepare_supplier_rfqs(bigint,integer,text,bigint[])',
         'existing.draft_claimed_at IS NULL AND existing.gmail_draft_id IS NULL',
         '(existing.draft_claimed_at IS NULL OR (existing.draft_claimed_at < now() - interval ''30 minutes'''
             || ' AND existing.draft_attempts < 3)) AND existing.gmail_draft_id IS NULL']
    ];
    i integer;
    fn regprocedure;
    def text;
BEGIN
    -- Edits of one function are applied together (the INSERT columns and values must change at once).
    FOR i IN 1 .. array_length(edits, 1) LOOP
        IF fn IS DISTINCT FROM edits[i][1]::regprocedure THEN
            fn := edits[i][1]::regprocedure;
            def := pg_get_functiondef(fn);
        END IF;
        IF array_length(string_to_array(def, edits[i][2]), 1) <> 2 THEN
            RAISE EXCEPTION '046: % does not contain % exactly once', fn, edits[i][2];
        END IF;
        def := replace(def, edits[i][2], edits[i][3]);
        IF i = array_length(edits, 1) OR edits[i + 1][1]::regprocedure <> fn THEN EXECUTE def; END IF;
    END LOOP;
END
$migration$;
