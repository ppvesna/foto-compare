BEGIN;

CREATE OR REPLACE FUNCTION record_production_sample_v1(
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
    OR NOT is_internal_production_user_v1(selected_job.id)
    OR NOT can_create_production_job_v1(selected_job.organization_id) THEN
    RAISE EXCEPTION 'Активную работу проверяет назначенный специалист проверки';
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
    inspection_id, sequence_no, protocol_owner_user_id, protocol_id,
    score, attempted_by, attempted_at
  ) VALUES (sample_id, 1, auth.uid(), clean_protocol_id,
    target_score, auth.uid(), clock_timestamp());

  UPDATE production_units SET
    status = CASE WHEN status = 'blocked' THEN status ELSE 'checking' END,
    updated_at = now()
  WHERE id = target_unit;
  UPDATE production_jobs SET updated_by = auth.uid(), updated_at = now()
  WHERE id = selected_job.id;
  RETURN sample_id;
END;
$$;

CREATE OR REPLACE FUNCTION record_production_sample_retry_v1(
  target_attempt UUID,
  target_protocol_id TEXT,
  target_score NUMERIC
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  sample_id UUID;
  previous_attempt_no INTEGER;
  next_attempt_no INTEGER;
  clean_id TEXT := trim(COALESCE(target_protocol_id, ''));
BEGIN
  IF length(clean_id) NOT BETWEEN 1 AND 160
    OR target_score IS NULL OR target_score NOT BETWEEN 0 AND 100 THEN
    RAISE EXCEPTION 'Invalid inspection result';
  END IF;

  SELECT sample.id, attempt.sequence_no INTO sample_id, previous_attempt_no
  FROM production_inspection_attempts AS attempt
  JOIN production_inspections AS sample ON sample.id = attempt.inspection_id
  JOIN production_units AS unit ON unit.id = sample.unit_id
  JOIN production_job_batches AS batch ON batch.id = unit.batch_id
  JOIN production_jobs AS job ON job.id = batch.job_id
  WHERE attempt.id = target_attempt AND job.status = 'active'
    AND is_internal_production_user_v1(job.id)
    AND can_create_production_job_v1(job.organization_id)
  FOR UPDATE OF sample;
  IF sample_id IS NULL THEN
    RAISE EXCEPTION 'Повторную проверку выполняет специалист проверки';
  END IF;

  IF EXISTS (
    SELECT 1 FROM production_inspection_attempts
    WHERE inspection_id = sample_id AND protocol_owner_user_id = auth.uid()
      AND protocol_id = clean_id
  ) THEN
    RETURN sample_id;
  END IF;

  SELECT max(sequence_no) + 1 INTO next_attempt_no
  FROM production_inspection_attempts WHERE inspection_id = sample_id;
  IF next_attempt_no <> previous_attempt_no + 1 THEN
    RAISE EXCEPTION 'У образца уже есть более свежая попытка. Обновите историю';
  END IF;

  INSERT INTO production_inspection_attempts(
    inspection_id, sequence_no, protocol_owner_user_id, protocol_id,
    score, attempted_by, attempted_at
  ) VALUES (sample_id, next_attempt_no, auth.uid(), clean_id,
    target_score, auth.uid(), clock_timestamp());
  -- Reset only after the new attempt is inserted successfully. A failed
  -- request or an idempotent retry must preserve the current decision.
  UPDATE production_inspections SET
    status = 'checking',
    decided_by = NULL,
    decided_at = NULL,
    decision_note = ''
  WHERE id = sample_id;
  RETURN sample_id;
END;
$$;

COMMIT;
