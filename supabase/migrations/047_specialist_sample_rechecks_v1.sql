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

  IF EXISTS (
    SELECT 1 FROM production_inspections AS sample
    JOIN production_units AS unit ON unit.id = sample.unit_id
    JOIN production_job_batches AS batch ON batch.id = unit.batch_id
    WHERE batch.job_id = selected_job.id AND sample.status = 'checking'
      AND EXISTS (
        SELECT 1 FROM production_inspection_attempts AS attempt
        WHERE attempt.inspection_id = sample.id
      )
  ) THEN
    RAISE EXCEPTION 'Сначала назначьте решение по проверенному образцу';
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

CREATE OR REPLACE FUNCTION decide_production_sample_v1(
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
  work_id UUID;
  clean_note TEXT := trim(COALESCE(target_note, ''));
BEGIN
  IF requested_decision IS NULL OR requested_decision NOT IN ('approved', 'blocked')
    OR length(clean_note) > 1000 THEN
    RAISE EXCEPTION 'Invalid sample decision';
  END IF;
  SELECT sample.id, job.id INTO sample_id, work_id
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
    RAISE EXCEPTION 'Решение по образцу принимает специалист проверки';
  END IF;

  UPDATE production_inspections AS sample SET
    status = requested_decision,
    decided_by = auth.uid(),
    decided_at = clock_timestamp(),
    decision_note = clean_note
  WHERE sample.id = sample_id AND sample.status = expected_status
    AND sample.status <> requested_decision
    AND EXISTS (
      SELECT 1 FROM production_inspection_attempts AS attempt
      WHERE attempt.id = target_attempt
        AND attempt.sequence_no = (
          SELECT max(latest.sequence_no) FROM production_inspection_attempts AS latest
          WHERE latest.inspection_id = sample.id
        )
        AND (sample.status <> 'blocked' OR requested_decision <> 'approved'
          OR attempt.attempted_at > sample.decided_at)
    );
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Статус или результат изменился. Для допуска заблокированного образца нужна повторная проверка';
  END IF;

  IF requested_decision = 'approved' THEN
    UPDATE production_job_blocks SET resolved_at = clock_timestamp(), resolved_by = auth.uid()
    WHERE job_id = work_id AND inspection_id = sample_id AND resolved_at IS NULL;
    IF FOUND THEN
      UPDATE production_jobs SET
        flow_state = CASE WHEN EXISTS (
          SELECT 1 FROM production_job_blocks
          WHERE job_id = work_id AND resolved_at IS NULL
        ) THEN 'blocked' ELSE 'ready' END,
        updated_at = clock_timestamp(), updated_by = auth.uid()
      WHERE id = work_id;
    END IF;
  END IF;
END;
$$;

CREATE FUNCTION record_production_sample_retry_v1(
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
  RETURN sample_id;
END;
$$;

CREATE FUNCTION list_production_inspection_history_v2(
  target_organization UUID,
  search_text TEXT DEFAULT '',
  result_limit INTEGER DEFAULT 100
)
RETURNS TABLE(
  attempt_id UUID, job_id UUID, job_number TEXT, customer_name TEXT,
  batch_no INTEGER, unit_no INTEGER, unit_type TEXT,
  inspection_no INTEGER, attempt_no INTEGER,
  protocol_owner_user_id UUID, protocol_id TEXT, score NUMERIC,
  attempted_by_user_id UUID, attempted_by_name TEXT, attempted_at TIMESTAMPTZ,
  decision_status TEXT, decision_note TEXT, sample_no BIGINT,
  rechecked_after_block BOOLEAN
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  WITH history AS MATERIALIZED (
    SELECT * FROM list_production_inspection_history_v1(
      target_organization, search_text, result_limit
    )
  ), sample_numbers AS (
    SELECT sample.id, row_number() OVER (
      PARTITION BY batch.job_id ORDER BY first_attempt.attempted_at, sample.id
    ) AS sample_no
    FROM (SELECT DISTINCT job_id FROM history) AS work
    JOIN production_job_batches AS batch ON batch.job_id = work.job_id
    JOIN production_units AS unit ON unit.batch_id = batch.id
    JOIN production_inspections AS sample ON sample.unit_id = unit.id
    JOIN LATERAL (
      SELECT attempt.attempted_at FROM production_inspection_attempts AS attempt
      WHERE attempt.inspection_id = sample.id ORDER BY attempt.sequence_no LIMIT 1
    ) AS first_attempt ON TRUE
  )
  SELECT history.*, sample_numbers.sample_no,
    sample.status = 'blocked' AND attempt.attempted_at > sample.decided_at
  FROM history
  JOIN production_inspection_attempts AS attempt ON attempt.id = history.attempt_id
  JOIN production_inspections AS sample ON sample.id = attempt.inspection_id
  JOIN sample_numbers ON sample_numbers.id = sample.id
  ORDER BY history.attempted_at DESC;
$$;

REVOKE ALL ON FUNCTION record_production_sample_retry_v1(UUID, TEXT, NUMERIC) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION list_production_inspection_history_v2(UUID, TEXT, INTEGER) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION record_production_sample_retry_v1(UUID, TEXT, NUMERIC) TO authenticated;
GRANT EXECUTE ON FUNCTION list_production_inspection_history_v2(UUID, TEXT, INTEGER) TO authenticated;

COMMIT;
