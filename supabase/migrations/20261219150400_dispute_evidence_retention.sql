-- How long dispute evidence is kept (ADR-0058, OD-76). The photos and statements the parties file
-- are personal data collected for one purpose, deciding the dispute, and some of them show the
-- inside of somebody's home. They are kept for `dispute.evidence_retention_days` (180 [A]) after the
-- dispute ends, resolved or withdrawn, and then erased: the files by the storage worker, which is
-- the only thing that can remove an object from Storage, and the rows here.
--
--   * **Why 180.** A card network accepts a chargeback for about 120 days after the payment [S],
--     and a dispute decided in the app can still become one: the evidence is what the platform
--     answers it with. 180 covers that with room. It is an assumption until counsel answers OD-76,
--     and a configuration value so the answer moves a row rather than a migration.
--   * **What stays.** The dispute itself (reason, outcome, amounts, the reason given to the
--     parties), the officer's note and the ledger postings: they are the record of a money decision
--     and are kept with the financial records. What goes is what each side filed and what an
--     officer asked them for.
--   * **Erasing an account does not erase this sooner.** The folders are the dispute's, not the
--     person's, so `erase_prefix` for a user never reaches them; the retention period is the limit.
--     That is the legal-claims basis the DPIA will have to name, and OD-76 asks counsel to confirm.

INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('dispute.evidence_retention_days', NULL, '180', false)
ON CONFLICT DO NOTHING;

-- When the evidence was erased. Parties can read it like the rest of the row (its grant is
-- table-level), which is the point: an empty evidence list then says why.
ALTER TABLE public.disputes ADD COLUMN evidence_purged_at timestamptz;

-- Bounded: never under 30 days, so a typo cannot erase the evidence for a chargeback still open,
-- and never over ten years.
CREATE FUNCTION private.dispute_evidence_retention_days()
RETURNS integer
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT least(greatest(private.alarm_threshold('dispute.evidence_retention_days', 180), 30), 3650);
$$;

-- Erases the evidence of disputes that ended more than the retention period ago. Returns how many
-- disputes were purged. Files in other buckets that staff filed as evidence (a job's own proof
-- photos, its receipts) belong to those buckets and their own retention; only the row pointing at
-- them goes.
CREATE FUNCTION private.purge_dispute_evidence(p_limit integer DEFAULT 200)
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_days    integer := private.dispute_evidence_retention_days();
  v_dispute record;
  v_rows    integer;
  v_asks    integer;
  v_count   integer := 0;
BEGIN
  FOR v_dispute IN
    SELECT d.id FROM public.disputes d
    WHERE d.status IN ('resolved', 'withdrawn')
      AND d.evidence_purged_at IS NULL
      AND d.resolved_at < now() - make_interval(days => v_days)
    ORDER BY d.resolved_at
    LIMIT least(greatest(coalesce(p_limit, 200), 1), 1000)
    FOR UPDATE SKIP LOCKED
  LOOP
    DELETE FROM public.dispute_evidence e WHERE e.dispute_id = v_dispute.id;
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    DELETE FROM public.dispute_info_requests i WHERE i.dispute_id = v_dispute.id;
    GET DIAGNOSTICS v_asks = ROW_COUNT;

    -- Anything uploaded to the folder goes, filed or not.
    IF EXISTS (SELECT 1 FROM storage.objects o
               WHERE o.bucket_id = 'dispute-evidence'
                 AND o.name LIKE v_dispute.id::text || '/%') THEN
      PERFORM private.emit_event('storage', v_dispute.id::text, 'storage.erase_prefix',
        jsonb_build_object('bucket', 'dispute-evidence', 'prefix', v_dispute.id::text || '/'));
    END IF;

    UPDATE public.disputes d SET evidence_purged_at = now() WHERE d.id = v_dispute.id;
    PERFORM private.audit_write('dispute.evidence_purged', 'disputes', v_dispute.id::text, NULL,
      jsonb_build_object('evidence_rows', v_rows, 'info_requests', v_asks,
                         'retention_days', v_days),
      'retention_elapsed');
    v_count := v_count + 1;
  END LOOP;
  RETURN v_count;
END $$;

REVOKE ALL ON FUNCTION private.dispute_evidence_retention_days(),
  private.purge_dispute_evidence(integer) FROM PUBLIC, anon, authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.schedule('dispute-evidence-retention', '41 3 * * *',
      $cron$SELECT private.purge_dispute_evidence()$cron$);
  END IF;
END $$;
