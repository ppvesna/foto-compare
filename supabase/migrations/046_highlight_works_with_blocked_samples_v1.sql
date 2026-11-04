BEGIN;

CREATE FUNCTION list_production_works_v3(
  target_organization UUID,
  search_text TEXT DEFAULT '',
  requested_view TEXT DEFAULT 'active',
  cursor_updated_at TIMESTAMPTZ DEFAULT NULL,
  cursor_id UUID DEFAULT NULL,
  page_size INTEGER DEFAULT 50
)
RETURNS TABLE(
  job_id UUID, job_number TEXT, customer_id UUID, customer_name TEXT,
  job_status TEXT, stage_code TEXT, flow_state TEXT,
  active_block_count BIGINT, updated_at TIMESTAMPTZ,
  can_advance BOOLEAN, can_assign_controllers BOOLEAN,
  can_block BOOLEAN, can_unblock BOOLEAN, is_customer BOOLEAN,
  can_create_batch BOOLEAN, can_complete BOOLEAN, can_restore BOOLEAN,
  has_blocked_samples BOOLEAN
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT work.*,
    CASE WHEN work.is_customer THEN FALSE ELSE EXISTS (
      SELECT 1
      FROM production_job_batches AS batch
      JOIN production_units AS unit ON unit.batch_id = batch.id
      JOIN production_inspections AS sample ON sample.unit_id = unit.id
      WHERE batch.job_id = work.job_id AND sample.status = 'blocked'
    ) END
  FROM list_production_works_v2(
    target_organization, search_text, requested_view,
    cursor_updated_at, cursor_id, page_size
  ) AS work
  ORDER BY work.updated_at DESC, work.job_id DESC;
$$;

-- The register already subscribes to production_jobs. Notify it when
-- the blocked-sample indicator may have changed.
CREATE FUNCTION notify_work_sample_block_change_v1()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  UPDATE production_jobs AS job
  SET updated_at = now(), updated_by = auth.uid()
  FROM production_units AS unit
  JOIN production_job_batches AS batch ON batch.id = unit.batch_id
  WHERE unit.id = NEW.unit_id AND job.id = batch.job_id;
  RETURN NEW;
END;
$$;

CREATE CONSTRAINT TRIGGER production_sample_block_changed
AFTER UPDATE ON production_inspections
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW
WHEN ((OLD.status = 'blocked') IS DISTINCT FROM (NEW.status = 'blocked'))
EXECUTE FUNCTION notify_work_sample_block_change_v1();

REVOKE ALL ON FUNCTION list_production_works_v3(UUID, TEXT, TEXT, TIMESTAMPTZ, UUID, INTEGER)
FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION list_production_works_v3(UUID, TEXT, TEXT, TIMESTAMPTZ, UUID, INTEGER)
TO authenticated;
REVOKE ALL ON FUNCTION notify_work_sample_block_change_v1() FROM PUBLIC, anon, authenticated;

COMMIT;
