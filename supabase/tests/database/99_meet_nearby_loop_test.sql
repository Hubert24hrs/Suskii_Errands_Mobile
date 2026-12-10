-- The swipe deck loops instead of ending (migration 20261210150000). Structural: the behaviour runs
-- through meet_nearby's daily set and counters, which the Meet discovery tests already exercise.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(5);

SELECT has_function('private', 'meet_pool_loop', ARRAY['uuid', 'date'], 'the loop pool exists');
SELECT ok(pg_get_functiondef('public.meet_nearby(text, integer)'::regprocedure)
  LIKE '%IF cardinality(v_ids) = 0 THEN%private.meet_pool_loop(v_uid, v_day - 6)%',
  'meet_nearby falls back to the loop pool when nobody new is left');
SELECT ok(pg_get_functiondef('private.meet_pool_loop(uuid, date)'::regprocedure)
  LIKE '%s.action = ''like'' OR s.pass_until = ''infinity''%',
  'the loop never brings back somebody liked or permanently passed');
SELECT ok(pg_get_functiondef('public.meet_nearby(text, integer)'::regprocedure)
  LIKE '%meet.nearby.max_per_day%',
  'the daily room is unchanged');
SELECT ok(NOT has_function_privilege('authenticated', 'private.meet_pool_loop(uuid, date)', 'EXECUTE'),
  'clients cannot call the loop pool');

SELECT * FROM finish();
