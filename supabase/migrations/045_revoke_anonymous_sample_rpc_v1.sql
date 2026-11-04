BEGIN;

-- Supabase default privileges grant anon access to new public functions
-- independently of the PUBLIC grant.
REVOKE EXECUTE ON FUNCTION record_production_sample_v1(UUID, TEXT, NUMERIC) FROM anon;
REVOKE EXECUTE ON FUNCTION decide_production_sample_v1(UUID, TEXT, TEXT, TEXT) FROM anon;

COMMIT;
