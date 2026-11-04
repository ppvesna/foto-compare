BEGIN;

-- A new protocol represents a new sample, even when another sample is
-- still waiting for an administrator's decision.
CREATE FUNCTION record_production_sample_v1(
  target_unit UUID,
  target_protocol_id TEXT,
  target_score NUMERIC
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  selected_job production_jobs%ROWTYPE;
  sample_id UUID;
  clean_protocol_id TEXT := trim(COALESCE(target_protocol_id, ''));
BEGIN
  SELECT job.* INTO selected_job
  FROM production_units AS unit
  JOIN production_job_batches AS batch ON batch.id = unit.batch_id
  JOIN production_jobs AS job ON job.id = batch.job_id
  WHERE unit.id = target_unit FOR UPDATE OF job;
  IF selected_job.id IS NULL OR selected_job.status <> 'active'
    OR NOT is_internal_production_user_v1(selected_job.id) THEN
    RAISE EXCEPTION 'Active work and internal production access required';
  END IF;
  IF length(clean_protocol_id) NOT BETWEEN 1 AND 160
    OR target_score IS NULL OR target_score NOT BETWEEN 0 AND 100 THEN
    RAISE EXCEPTION 'Invalid inspection result';
  END IF;

  PERFORM 1 FROM production_units WHERE id = target_unit FOR UPDATE;
  SELECT attempt.inspection_id INTO sample_id
  FROM production_inspection_attempts AS attempt
  JOIN production_inspections AS inspection ON inspection.id = attempt.inspection_id
  WHERE attempt.protocol_owner_user_id = auth.uid()
    AND attempt.protocol_id = clean_protocol_id
    AND inspection.unit_id = target_unit;
  IF sample_id IS NOT NULL THEN
    RETURN sample_id;
  END IF;

  INSERT INTO production_inspections(unit_id, sequence_no, started_by)
  SELECT target_unit, COALESCE(MAX(sequence_no), 0) + 1, auth.uid()
  FROM production_inspections WHERE unit_id = target_unit
  RETURNING id INTO sample_id;
  INSERT INTO production_inspection_attempts(
    inspection_id, sequence_no, protocol_owner_user_id, protocol_id, score, attempted_by
  ) VALUES (sample_id, 1, auth.uid(), clean_protocol_id, target_score, auth.uid());

  UPDATE production_units SET
    status = CASE WHEN status = 'blocked' THEN status ELSE 'checking' END,
    updated_at = now()
  WHERE id = target_unit;
  UPDATE production_jobs SET updated_by = auth.uid(), updated_at = now()
  WHERE id = selected_job.id;
  RETURN sample_id;
END;
$$;

CREATE FUNCTION decide_production_sample_v1(
  target_attempt UUID,
  expected_status TEXT,
  requested_decision TEXT,
  target_note TEXT DEFAULT ''
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  sample_id UUID;
  job_id_for_sample UUID;
  clean_note TEXT := trim(COALESCE(target_note, ''));
  legacy_block RECORD;
BEGIN
  IF length(clean_note) > 1000 THEN
    RAISE EXCEPTION 'Decision note must be at most 1000 characters';
  END IF;
  SELECT inspection.id, job.id INTO sample_id, job_id_for_sample
  FROM production_inspection_attempts AS attempt
  JOIN production_inspections AS inspection ON inspection.id = attempt.inspection_id
  JOIN production_units AS unit ON unit.id = inspection.unit_id
  JOIN production_job_batches AS batch ON batch.id = unit.batch_id
  JOIN production_jobs AS job ON job.id = batch.job_id
  WHERE attempt.id = target_attempt AND job.status = 'active'
    AND is_internal_production_user_v1(job.id)
    AND (
      (requested_decision = 'approved'
        AND has_organization_role_v2(job.organization_id, ARRAY['admin']))
      OR
      (requested_decision = 'blocked'
        AND has_organization_role_v2(job.organization_id, ARRAY['employee']))
    )
  FOR UPDATE OF inspection;
  IF sample_id IS NULL THEN
    RAISE EXCEPTION 'Sample decision permission required';
  END IF;

  UPDATE production_inspections SET
    status = requested_decision,
    decided_by = auth.uid(),
    decided_at = now(),
    decision_note = clean_note
  WHERE id = sample_id AND status = expected_status
    AND status <> requested_decision;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Sample status changed. Refresh and try again.';
  END IF;

  -- Earlier clients created work blocks for sample decisions. Resolve only
  -- those tied to this inspection when an administrator admits the sample.
  IF requested_decision = 'approved' THEN
    FOR legacy_block IN
      SELECT id FROM production_job_blocks
      WHERE job_id = job_id_for_sample AND inspection_id = sample_id
        AND resolved_at IS NULL
    LOOP
      PERFORM resolve_production_job_block_v1(legacy_block.id, clean_note);
    END LOOP;
  END IF;
END;
$$;

-- Keep the legacy entry point under the same role rules.
CREATE OR REPLACE FUNCTION decide_production_inspection_v1(
  target_unit UUID,
  requested_decision TEXT,
  target_note TEXT DEFAULT ''
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  attempt_id UUID;
BEGIN
  SELECT attempt.id INTO attempt_id
  FROM production_inspections AS inspection
  JOIN production_inspection_attempts AS attempt ON attempt.inspection_id = inspection.id
  WHERE inspection.unit_id = target_unit AND inspection.status = 'checking'
  ORDER BY inspection.sequence_no DESC, attempt.sequence_no DESC LIMIT 1;
  PERFORM decide_production_sample_v1(
    attempt_id, 'checking', requested_decision, target_note
  );
END;
$$;

REVOKE ALL ON FUNCTION record_production_sample_v1(UUID, TEXT, NUMERIC) FROM PUBLIC;
REVOKE ALL ON FUNCTION decide_production_sample_v1(UUID, TEXT, TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION record_production_sample_v1(UUID, TEXT, NUMERIC) TO authenticated;
GRANT EXECUTE ON FUNCTION decide_production_sample_v1(UUID, TEXT, TEXT, TEXT) TO authenticated;

COMMIT;
