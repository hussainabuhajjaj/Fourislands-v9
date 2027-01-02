#!/usr/bin/env bash
set -euo pipefail

# Emit a self-contained script for the already deployed aviation stack.
source_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)

phase=${1:?Specify sourcing, quote, supplier-shortlist, supplier-purchase, supplier-rfq, or marketplace-panel}
case "$phase" in
    sourcing)
        prerequisite=003_intake.sql
        migrations=(004_sourcing.sql 005_sourcing_operations.sql)
        ;;
    quote)
        prerequisite=005_sourcing_operations.sql
        migrations=(006_quote_exchange_rates.sql 007_quote_margin_inputs.sql
            008_quote_versions.sql 009_quote_request_lookup.sql 010_quote_export_tracking.sql
            011_quote_client_mapping.sql 012_verified_purchase_orders.sql 013_supplier_quote_intake.sql)
        ;;
    supplier-shortlist)
        prerequisite=013_supplier_quote_intake.sql
        migrations=(014_reviewed_supplier_shortlist.sql)
        ;;
    supplier-purchase)
        prerequisite=014_reviewed_supplier_shortlist.sql
        migrations=(015_supplier_purchase_export.sql)
        ;;
    supplier-rfq)
        prerequisite=015_supplier_purchase_export.sql
        migrations=(016_supplier_rfq_export.sql)
        ;;
    marketplace-panel)
        prerequisite=016_supplier_rfq_export.sql
        migrations=(017_marketplace_deal_panel.sql)
        ;;
    panel-shortlist)
        prerequisite=017_marketplace_deal_panel.sql
        migrations=(018_panel_supplier_shortlist.sql)
        ;;
    panel-rfq)
        prerequisite=018_panel_supplier_shortlist.sql
        migrations=(019_panel_rfq_export.sql)
        ;;
    panel-sourcing-records)
        prerequisite=019_panel_rfq_export.sql
        migrations=(020_panel_sourcing_records.sql)
        ;;
    panel-buyer-quotes)
        prerequisite=020_panel_sourcing_records.sql
        migrations=(021_panel_buyer_quotes.sql)
        ;;
    panel-documents)
        prerequisite=021_panel_buyer_quotes.sql
        migrations=(022_panel_deal_documents.sql)
        ;;
    shipping-readiness)
        prerequisite=022_panel_deal_documents.sql
        migrations=(023_shipping_readiness.sql)
        ;;
    agent-controls)
        prerequisite=023_shipping_readiness.sql
        migrations=(024_agent_controls.sql)
        ;;
    agent-board)
        prerequisite=024_agent_controls.sql
        migrations=(025_agent_board.sql)
        ;;
    agent-sending)
        prerequisite=025_agent_board.sql
        migrations=(026_agent_sending.sql)
        ;;
    rfq-sent)
        prerequisite=026_agent_sending.sql
        migrations=(027_rfq_sent_on_send.sql)
        ;;
    negotiation)
        prerequisite=027_rfq_sent_on_send.sql
        migrations=(028_negotiation.sql)
        ;;
    mailbox-agent)
        prerequisite=028_negotiation.sql
        migrations=(029_mailbox_agent.sql)
        ;;
    buyer-replies)
        prerequisite=029_mailbox_agent.sql
        migrations=(030_buyer_reply_negotiation.sql)
        ;;
    agent-grants)
        prerequisite=030_buyer_reply_negotiation.sql
        migrations=(031_intake_role_grants.sql)
        ;;
    supplier-finder)
        prerequisite=031_intake_role_grants.sql
        migrations=(032_supplier_finder.sql)
        ;;
    supplier-search-note)
        prerequisite=032_supplier_finder.sql
        migrations=(033_supplier_search_note.sql)
        ;;
    deal-terms)
        prerequisite=033_supplier_search_note.sql
        migrations=(034_deal_terms_and_rfq_autostart.sql)
        ;;
    rfq-signature)
        prerequisite=034_deal_terms_and_rfq_autostart.sql
        migrations=(035_rfq_signature.sql)
        ;;
    supplier-replies)
        prerequisite=035_rfq_signature.sql
        migrations=(036_supplier_reply_reader.sql)
        ;;
    supplier-colleagues)
        prerequisite=036_supplier_reply_reader.sql
        migrations=(037_supplier_colleague_mail.sql)
        ;;
    relink-other-mail)
        prerequisite=037_supplier_colleague_mail.sql
        migrations=(038_relink_other_mail.sql)
        ;;
    supplier-follow-up)
        prerequisite=038_relink_other_mail.sql
        migrations=(039_supplier_follow_up.sql)
        ;;
    buyer-context)
        prerequisite=039_supplier_follow_up.sql
        migrations=(040_buyer_context.sql)
        ;;
    reports)
        prerequisite=040_buyer_context.sql
        migrations=(041_add_suppliers_after_rfq.sql 042_agent_reports.sql)
        ;;
    clarifications)
        prerequisite=042_agent_reports.sql
        migrations=(043_supplier_clarifications.sql)
        ;;
    offer-to-quote)
        prerequisite=043_supplier_clarifications.sql
        migrations=(044_offer_to_quote.sql)
        ;;
    agent-rfq-ninja)
        prerequisite=044_offer_to_quote.sql
        migrations=(045_agent_rfq_invoice_ninja.sql)
        ;;
    rfq-draft-retry)
        prerequisite=045_agent_rfq_invoice_ninja.sql
        migrations=(046_rfq_draft_retry.sql)
        ;;
    reject-over-target)
        prerequisite=046_rfq_draft_retry.sql
        migrations=(047_reject_over_target_offers.sql)
        ;;
    finder-model-fallback)
        prerequisite=047_reject_over_target_offers.sql
        migrations=(048_finder_model_fallback.sql)
        ;;
    act-on-latest-mail)
        prerequisite=048_finder_model_fallback.sql
        migrations=(049_act_on_latest_mail.sql)
        ;;
    over-target-end)
        prerequisite=049_act_on_latest_mail.sql
        migrations=(050_over_target_end.sql)
        ;;
    supplier-auto-send)
        prerequisite=050_over_target_end.sql
        migrations=(051_auto_send_supplier_mail.sql)
        ;;
    auto-approve-found)
        prerequisite=051_auto_send_supplier_mail.sql
        migrations=(052_auto_approve_found_suppliers.sql)
        ;;
    stockmarket-digest)
        prerequisite=052_auto_approve_found_suppliers.sql
        migrations=(053_stockmarket_digest_deals.sql)
        ;;
    reply-marks-rfq-sent)
        prerequisite=053_stockmarket_digest_deals.sql
        migrations=(054_supplier_reply_marks_rfq_sent.sql)
        ;;
    failed-send-needs-operator)
        prerequisite=054_supplier_reply_marks_rfq_sent.sql
        migrations=(055_failed_send_needs_operator.sql)
        ;;
    retry-failed-send)
        prerequisite=055_failed_send_needs_operator.sql
        migrations=(056_retry_failed_send.sql)
        ;;
    retry-each-failed-rfq)
        prerequisite=056_retry_failed_send.sql
        migrations=(057_retry_each_failed_rfq.sql)
        ;;
    rfq-subject-links-reply)
        prerequisite=057_retry_each_failed_rfq.sql
        migrations=(058_rfq_subject_links_reply.sql)
        ;;
    hand-sent-rfqs)
        prerequisite=058_rfq_subject_links_reply.sql
        migrations=(059_hand_sent_rfqs.sql)
        ;;
    answer-supplier-questions)
        prerequisite=059_hand_sent_rfqs.sql
        migrations=(060_answer_supplier_questions.sql)
        ;;
    send-approved-buyer-quotes)
        prerequisite=060_answer_supplier_questions.sql
        migrations=(061_send_approved_buyer_quotes.sql)
        ;;
    deal-markup)
        prerequisite=061_send_approved_buyer_quotes.sql
        migrations=(062_deal_markup.sql)
        ;;
    record-no-answer)
        prerequisite=062_deal_markup.sql
        migrations=(063_record_no_answer.sql)
        ;;
    search-again)
        prerequisite=063_record_no_answer.sql
        migrations=(064_search_again.sql)
        ;;
    unseen-listing)
        prerequisite=064_search_again.sql
        migrations=(065_unseen_listing.sql)
        ;;
    offer-without-validity)
        prerequisite=065_unseen_listing.sql
        migrations=(066_offer_without_validity.sql)
        ;;
    pricing-owner-rights)
        prerequisite=066_offer_without_validity.sql
        migrations=(067_pricing_input_owner_rights.sql)
        ;;
    ask-buyer-condition)
        prerequisite=067_pricing_input_owner_rights.sql
        migrations=(068_ask_buyer_about_condition.sql)
        ;;
    offer-changed)
        prerequisite=068_ask_buyer_about_condition.sql
        migrations=(069_offer_changed_after_quote.sql)
        ;;
    offer-price-changed)
        prerequisite=069_offer_changed_after_quote.sql
        migrations=(070_offer_price_changed.sql)
        ;;
    agents-run-deals)
        prerequisite=070_offer_price_changed.sql
        migrations=(071_agents_run_deals.sql 072_agents_handle_orders.sql)
        ;;
    manager-findings)
        prerequisite=072_agents_handle_orders.sql
        migrations=(073_manager_findings.sql)
        ;;
    quote-block-reason)
        prerequisite=073_manager_findings.sql
        migrations=(074_quote_block_reason.sql)
        ;;
    supplier-leads)
        prerequisite=074_quote_block_reason.sql
        migrations=(075_supplier_leads.sql)
        ;;
    open-offer-step)
        prerequisite=075_supplier_leads.sql
        migrations=(076_open_offer_after_refusal.sql)
        ;;
    reply-reporting)
        prerequisite=076_open_offer_after_refusal.sql
        migrations=(077_reply_reporting.sql)
        ;;
    unread-price)
        prerequisite=077_reply_reporting.sql
        migrations=(078_unread_price.sql)
        ;;
    notifications)
        prerequisite=078_unread_price.sql
        migrations=(079_agent_notifications.sql)
        ;;
    hidden-reply)
        prerequisite=079_agent_notifications.sql
        migrations=(080_hidden_supplier_reply.sql)
        ;;
    offer-without-email)
        prerequisite=080_hidden_supplier_reply.sql
        migrations=(081_offer_without_buyer_email.sql)
        ;;
    repeated-follow-up)
        prerequisite=081_offer_without_buyer_email.sql
        migrations=(082_repeated_follow_up.sql)
        ;;
    offer-reminder)
        prerequisite=082_repeated_follow_up.sql
        migrations=(083_incomplete_offer_reminder.sql)
        ;;
    open-reply-stays)
        prerequisite=083_incomplete_offer_reminder.sql
        migrations=(084_open_reply_stays.sql)
        ;;
    newest-open-reply)
        prerequisite=084_open_reply_stays.sql
        migrations=(085_newest_open_reply.sql)
        ;;
    adverts-leave-board)
        prerequisite=085_newest_open_reply.sql
        migrations=(086_adverts_leave_board.sql)
        ;;
    flagged-reply-reason)
        prerequisite=086_adverts_leave_board.sql
        migrations=(087_flagged_reply_reason.sql)
        ;;
    *)
        printf 'Unknown deployment phase: %s\n' "$phase" >&2
        exit 2
        ;;
esac

printf 'migration_phase=%s\n' "$phase"
cat <<'REMOTE'
set -euo pipefail
umask 077
test "$(id -u)" = 0
cd /opt/fourislands-aviation
backup_dir=/var/backups/fourislands-aviation
install -d -m 0700 -- "$backup_dir"
backup=$(mktemp "$backup_dir/pre-$migration_phase.XXXXXX.dump")
compose=(bash ./docker-command.sh compose)
"${compose[@]}" exec -T postgres sh -ec 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc' > "$backup"
"${compose[@]}" exec -T postgres pg_restore --list < "$backup" >/dev/null
printf 'Verified pre-migration database backup: %s\n' "$backup"
REMOTE

cat <<'REMOTE'
"${compose[@]}" exec -T postgres sh -ec 'psql -X -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB"' <<'FOURISLANDS_SQL'
BEGIN;
SELECT pg_advisory_xact_lock(735920, 2);
REMOTE
printf "DO \$check\$ BEGIN IF NOT EXISTS (SELECT FROM aviation_migrations.applied WHERE version = '%s') THEN RAISE EXCEPTION 'Required migration is missing: %s'; END IF; END \$check\$;\n" "$prerequisite" "$prerequisite"

for name in "${migrations[@]}"; do
    printf "SELECT NOT EXISTS (SELECT FROM aviation_migrations.applied WHERE version = '%s') AS pending \\gset\n" "$name"
    printf '%s\n' '\if :pending'
    cat -- "$source_dir/db/migrations/$name"
    printf "\nINSERT INTO aviation_migrations.applied (version) VALUES ('%s');\n" "$name"
    printf '%s\n' '\endif'
done

printf 'COMMIT;\nSELECT version FROM aviation_migrations.applied WHERE version IN ('
separator=''
for name in "${migrations[@]}"; do
    printf "%s'%s'" "$separator" "$name"
    separator=', '
done
printf ') ORDER BY version;\nFOURISLANDS_SQL\n'
