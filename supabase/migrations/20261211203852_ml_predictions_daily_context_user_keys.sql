-- Key log.ml_predictions and log.daily_context on (user_id, day), as ml/predict.py and
-- scripts/sync_daily_context.py expect. Same as section 1 of 20261206223000_code_review_hardening.
DO $$
DECLARE
  v_owner uuid;
  v_pk text;
BEGIN
  SELECT user_id INTO v_owner FROM log.owner WHERE singleton LIMIT 1;

  IF v_owner IS NOT NULL THEN
    UPDATE log.ml_predictions SET user_id = v_owner WHERE user_id IS NULL;
    UPDATE log.daily_context SET user_id = v_owner WHERE user_id IS NULL;
  END IF;

  ALTER TABLE log.ml_predictions
    ALTER COLUMN user_id SET DEFAULT log.current_user_id(),
    ALTER COLUMN user_id SET NOT NULL;

  SELECT conname INTO v_pk
  FROM pg_constraint
  WHERE conrelid = 'log.ml_predictions'::regclass AND contype = 'p';
  IF v_pk IS NOT NULL THEN
    EXECUTE format('ALTER TABLE log.ml_predictions DROP CONSTRAINT %I', v_pk);
  END IF;
  ALTER TABLE log.ml_predictions ADD PRIMARY KEY (user_id, day);

  ALTER TABLE log.daily_context
    ALTER COLUMN user_id SET DEFAULT log.current_user_id(),
    ALTER COLUMN user_id SET NOT NULL;

  SELECT conname INTO v_pk
  FROM pg_constraint
  WHERE conrelid = 'log.daily_context'::regclass AND contype = 'p';
  IF v_pk IS NOT NULL THEN
    EXECUTE format('ALTER TABLE log.daily_context DROP CONSTRAINT %I', v_pk);
  END IF;
  ALTER TABLE log.daily_context ADD PRIMARY KEY (user_id, day);
END $$;
