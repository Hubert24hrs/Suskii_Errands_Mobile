-- Migration 20261208120800: an assistant message may open a listed page, and only a listed one.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(4);

INSERT INTO auth.users (id, phone) VALUES ('c1111111-1111-4111-8111-999999990105', '2348000099105');
INSERT INTO public.ai_conversations (id, user_id, country_code)
VALUES ('c1111111-1111-4111-8111-999999990106', 'c1111111-1111-4111-8111-999999990105', 'NG');

SELECT lives_ok($$INSERT INTO public.ai_messages (conversation_id, user_id, role, body, proposed_action)
  VALUES ('c1111111-1111-4111-8111-999999990106', 'c1111111-1111-4111-8111-999999990105', 'assistant',
          'Here is the plans page.', 'open_page:meet_vip')$$, 'a listed page is stored');
SELECT lives_ok($$INSERT INTO public.ai_messages (conversation_id, user_id, role, body, proposed_action)
  VALUES ('c1111111-1111-4111-8111-999999990106', 'c1111111-1111-4111-8111-999999990105', 'assistant',
          'Your wallet.', 'open_page:wallet')$$, 'so is the wallet');
SELECT throws_ok($$INSERT INTO public.ai_messages (conversation_id, user_id, role, body, proposed_action)
  VALUES ('c1111111-1111-4111-8111-999999990106', 'c1111111-1111-4111-8111-999999990105', 'assistant',
          'No.', 'open_page:admin_console')$$, '23514', NULL, 'a page off the list is refused');
SELECT throws_ok($$INSERT INTO public.ai_messages (conversation_id, user_id, role, body, proposed_action)
  VALUES ('c1111111-1111-4111-8111-999999990106', 'c1111111-1111-4111-8111-999999990105', 'assistant',
          'No.', 'open_page:')$$, '23514', NULL, 'and so is a page with no key');

SELECT * FROM finish();
ROLLBACK;
