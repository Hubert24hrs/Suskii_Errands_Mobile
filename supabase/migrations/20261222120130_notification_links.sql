-- C7, V3 and V8 (fix round 2026-12-22). Three alerts opened the wrong page.
--
--   * A chat message linked to the conversation's own id. The app and the website find a chat by
--     its job, so the tap opened an empty chat and a reply typed there was refused. The link is now
--     the job's, and the params carry it.
--   * A customer's counter-offer sent the provider to the customer's request page, which the app
--     answers with the job feed. It now opens their own offers.
--   * A missed call sent both sides to `/jobs/<id>`, which the app reads by the mode it is in. A
--     provider or a worker now gets the provider's link.
--
-- Server side only, so apps already installed are repaired too. Alerts already stored keep the
-- link they have.

-- Replaced whole. Otherwise the 20260918120900 definition.
CREATE OR REPLACE FUNCTION private.messages_notify()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_request  uuid;
  v_customer uuid;
  v_provider uuid;
  v_target   uuid;
BEGIN
  SELECT c.request_id, r.customer_id, coalesce(j.worker_id, j.provider_id)
  INTO v_request, v_customer, v_provider
  FROM public.conversations c
  JOIN public.requests r ON r.id = c.request_id
  LEFT JOIN public.jobs j ON j.request_id = c.request_id
  WHERE c.id = NEW.conversation_id;

  v_target := CASE WHEN NEW.sender_id = v_customer THEN v_provider ELSE v_customer END;
  -- The body is not in the notification: a message preview on a lock screen is a message read by
  -- whoever is holding the phone.
  PERFORM private.notify(v_target, 'chat_message', 'notifChatMessageTitle', 'notifChatMessageBody',
    jsonb_build_object('request_id', v_request, 'conversation_id', NEW.conversation_id,
                       'message_id', NEW.id, 'type', NEW.type),
    '/chat/' || v_request::text);
  RETURN NULL;
END $$;

-- Replaced whole. Otherwise the 20260918120900 definition.
CREATE OR REPLACE FUNCTION private.offers_notify()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_customer uuid;
  v_target   uuid;
BEGIN
  SELECT r.customer_id INTO v_customer FROM public.requests r WHERE r.id = NEW.request_id;

  IF TG_OP = 'INSERT' THEN
    -- A new offer goes to the counterparty: the side that did not write it.
    v_target := CASE WHEN NEW.author_side = 'provider' THEN v_customer ELSE NEW.provider_id END;
    PERFORM private.notify(v_target,
      CASE WHEN NEW.round = 1 THEN 'offer_received'::public.notification_kind
           ELSE 'offer_countered'::public.notification_kind END,
      CASE WHEN NEW.round = 1 THEN 'notifOfferReceivedTitle' ELSE 'notifOfferCounteredTitle' END,
      CASE WHEN NEW.round = 1 THEN 'notifOfferReceivedBody' ELSE 'notifOfferCounteredBody' END,
      jsonb_build_object('request_id', NEW.request_id, 'offer_id', NEW.id,
                         'amount_minor', NEW.amount_minor, 'currency', NEW.currency,
                         'round', NEW.round),
      CASE WHEN NEW.author_side = 'provider'
           THEN '/requests/' || NEW.request_id::text || '/offers'
           ELSE '/offers' END);
    RETURN NEW;
  END IF;

  IF NEW.status = 'accepted' AND OLD.status IS DISTINCT FROM NEW.status THEN
    PERFORM private.notify(NEW.provider_id, 'offer_accepted',
      'notifOfferAcceptedTitle', 'notifOfferAcceptedBody',
      jsonb_build_object('request_id', NEW.request_id, 'offer_id', NEW.id,
                         'amount_minor', NEW.amount_minor, 'currency', NEW.currency),
      '/provider/jobs/' || NEW.request_id::text);
  ELSIF NEW.status = 'expired' AND OLD.status = 'pending'
        AND NEW.status_reason = 'sibling_accepted' THEN
    -- The losing provider is told plainly, and told nothing about who won or for how much.
    PERFORM private.notify(NEW.provider_id, 'offer_expired',
      'notifOfferLostTitle', 'notifOfferLostBody',
      jsonb_build_object('request_id', NEW.request_id, 'offer_id', NEW.id), NULL);
  END IF;
  RETURN NEW;
END $$;

-- Replaced whole. Otherwise the 20260921120500 definition.
CREATE OR REPLACE FUNCTION private.record_missed_call(p_call public.calls)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_conv     uuid;
  v_customer uuid;
BEGIN
  SELECT c.id INTO v_conv FROM public.conversations c WHERE c.request_id = p_call.request_id;
  IF NOT FOUND THEN
    INSERT INTO public.conversations (request_id) VALUES (p_call.request_id)
    ON CONFLICT (request_id) DO UPDATE SET request_id = excluded.request_id
    RETURNING id INTO v_conv;
  END IF;

  -- No body: the type says what happened and the app renders it. A sentence here would be
  -- English in somebody else's language.
  INSERT INTO public.messages (conversation_id, sender_id, type, body)
  VALUES (v_conv, p_call.caller_id, 'system', NULL);

  SELECT r.customer_id INTO v_customer FROM public.requests r WHERE r.id = p_call.request_id;
  PERFORM private.notify(p_call.callee_id, 'call_missed',
    'notification.call.missed.title', 'notification.call.missed.body',
    jsonb_build_object('request_id', p_call.request_id, 'call_id', p_call.id),
    CASE WHEN p_call.callee_id = v_customer THEN '/jobs/' ELSE '/provider/jobs/' END
      || p_call.request_id::text);
END $$;
