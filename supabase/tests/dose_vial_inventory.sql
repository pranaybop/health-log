-- Run against a migrated test database. Every row belongs to a fresh synthetic owner.
BEGIN;
DO $$
DECLARE
  owner_id uuid := gen_random_uuid();
  other_id uuid := gen_random_uuid();
  original uuid := gen_random_uuid();
  next_vial uuid := gen_random_uuid();
  key uuid := gen_random_uuid();
  receipt jsonb;
  replay jsonb;
  another uuid;
  logged uuid;
BEGIN
  INSERT INTO log.vials(id,user_id,compound,total_mg,remaining_mg,total_units,remaining_units,created_at)
    VALUES (original,owner_id,'tirzepatide',5,5,50,50,now()-interval '4 days'),
           (next_vial,owner_id,'tirzepatide',5,5,50,50,now()-interval '3 days'),
           (gen_random_uuid(),other_id,'tirzepatide',10,10,100,100,now()-interval '6 days');
  -- A known expired vial must be bypassed, even when it was previously opened.
  INSERT INTO log.vials(user_id,compound,total_mg,remaining_mg,started_on,expired_on)
    VALUES (owner_id,'tirzepatide',10,10,current_date-20,current_date-2);
  receipt := public.log_write_for(owner_id, 'dose_log', jsonb_build_object(
    'compound','tirzepatide','dose_mg',1.25,'request_id',key));
  ASSERT receipt->>'vial_inventory' = 'updated', receipt::text;
  logged := (receipt->>'id')::uuid;
  ASSERT (SELECT remaining_mg=3.75 AND remaining_units=37.5 AND opened_at IS NOT NULL FROM log.vials WHERE id=original);
  ASSERT (SELECT opened_at IS NULL AND remaining_mg=5 FROM log.vials WHERE id=next_vial);
  replay := public.log_write_for(owner_id,'dose_log',jsonb_build_object('compound','tirzepatide','dose_mg',1.25,'request_id',key));
  ASSERT replay = receipt;
  ASSERT (SELECT count(*)=1 FROM log.doses WHERE user_id=owner_id);

  UPDATE log.doses SET dose_mg=1.5 WHERE id=logged;
  UPDATE log.doses SET dose_mg=1.5, notes='corrected note' WHERE id=logged;
  ASSERT (SELECT remaining_mg=3.5 AND remaining_units=35 FROM log.vials WHERE id=original);
  INSERT INTO log.doses(id,user_id,taken_at,compound,dose_mg) VALUES (logged,owner_id,now(),'tirzepatide',1.5)
    ON CONFLICT(id) DO NOTHING;
  ASSERT (SELECT remaining_mg=3.5 FROM log.vials WHERE id=original);
  INSERT INTO log.doses(user_id,taken_at,compound,dose_mg,skipped)
    VALUES(owner_id,now(),'tirzepatide',4,true) RETURNING id INTO another;
  ASSERT (SELECT opened_at IS NULL FROM log.vials WHERE id=next_vial);
  UPDATE log.doses SET skipped=false WHERE id=another;
  ASSERT (SELECT remaining_mg=1 AND remaining_units=10 AND opened_at IS NOT NULL FROM log.vials WHERE id=next_vial);
  UPDATE log.doses SET skipped=true WHERE id=another;
  ASSERT (SELECT remaining_mg=5 AND opened_at IS NOT NULL FROM log.vials WHERE id=next_vial);

  DELETE FROM log.doses WHERE id=logged;
  ASSERT (SELECT remaining_mg=5 AND remaining_units=50 FROM log.vials WHERE id=original);
  ASSERT public.log_write_for(owner_id,'dose_log',jsonb_build_object('compound','tirzepatide','dose_mg',1.25,'request_id',key))=receipt;
  ASSERT NOT EXISTS (SELECT FROM log.doses WHERE id=logged);
  ASSERT (SELECT bool_and(opened_at IS NULL AND remaining_mg=10) FROM log.vials WHERE user_id=other_id);
  replay := public.log_write_for(owner_id,'dose_log','{"compound":"tirzepatide","dose_mg":30}'::jsonb);
  ASSERT replay->>'vial_inventory'='unassigned', replay::text;
  ASSERT (SELECT remaining_mg=5 FROM log.vials WHERE id=original);
  ASSERT (SELECT count(*)=1 FROM log.doses WHERE user_id=owner_id AND dose_mg=30);

  -- A mass-only vial must work with both quantities reported, without inventing a unit balance.
  INSERT INTO log.vials(user_id,compound,total_mg,remaining_mg,created_at)
    VALUES(owner_id,'retatrutide',8,8,now()-interval '2 days');
  UPDATE log.doses SET compound='retatrutide',dose_mg=0.75,units=7.5,skipped=false WHERE id=another;
  ASSERT (SELECT remaining_mg=7.25 AND remaining_units IS NULL FROM log.vials WHERE user_id=owner_id AND compound='retatrutide');
  ASSERT (SELECT remaining_mg=5 FROM log.vials WHERE id=next_vial);

  -- Passcode calls supply a null user to the RPC. They share their receipt with the owner account.
  UPDATE log.owner SET user_id=owner_id WHERE singleton;
  key := gen_random_uuid();
  receipt := public.log_write_for(NULL, 'dose_log', jsonb_build_object(
    'compound','tirzepatide','dose_mg',1.25,'request_id',key));
  ASSERT receipt->>'vial_inventory'='updated', receipt::text;
  ASSERT public.log_write_for(NULL,'dose_log',jsonb_build_object(
    'compound','tirzepatide','dose_mg',1.25,'request_id',key))=receipt;
  ASSERT public.log_write_for(owner_id,'dose_log',jsonb_build_object(
    'compound','tirzepatide','dose_mg',1.25,'request_id',key))=receipt;
  ASSERT (SELECT count(*)=1 FROM log.dose_write_receipts WHERE user_id=owner_id AND request_id=key);
  ASSERT (SELECT remaining_mg=3.75 FROM log.vials WHERE id=original);

  -- The same request ID is independent for another account.
  replay := public.log_write_for(other_id, 'dose_log', jsonb_build_object(
    'compound','tirzepatide','dose_mg',1.25,'request_id',key));
  ASSERT replay->>'ok'='true' AND replay->>'id' <> receipt->>'id';
  ASSERT (SELECT count(*)=1 FROM log.doses WHERE user_id=other_id);
END $$;
ROLLBACK;
