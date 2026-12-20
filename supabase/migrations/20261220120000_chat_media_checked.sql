-- Audit 2026-12-19b, finding A.13 (High, live): the job chat's photo button sent the fixed path
-- `mock://media/photo.jpg`, and `send_message` accepted it, because it checked only that an image
-- or a voice note named some path. `submit_proof`, `submit_kyc_step` and `create_request` each
-- require their upload to exist, and refuse with ERR_UPLOAD_NOT_FOUND; the 2026-12-18 inputs pass
-- missed this one.
--
-- A chat file now has to be in `chat-media`, in this job's folder (the first folder, which the
-- bucket's insert and read policies take as the request id), and actually there. A path on any
-- other kind of message is refused rather than stored where nothing would ever show it.
--
-- Otherwise the 20261218150400 definition.

CREATE OR REPLACE FUNCTION public.send_message(
  p_idempotency_key text,
  p_request_id uuid,
  p_body text DEFAULT NULL,
  p_type public.chat_message_type DEFAULT 'text',
  p_media_path text DEFAULT NULL,
  p_offer_id uuid DEFAULT NULL,
  p_lat double precision DEFAULT NULL,
  p_lng double precision DEFAULT NULL
)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_conv   uuid;
  v_id     bigint;
  v_body   text := nullif(btrim(coalesce(p_body, '')), '');
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'send_message',
    jsonb_build_object('request_id', p_request_id, 'type', p_type, 'body', p_body,
                       'media_path', p_media_path));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'message_id')::bigint;
  END IF;

  IF NOT private.is_job_participant(p_request_id) THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF NOT private.chat_is_open(p_request_id) THEN
    RAISE EXCEPTION 'ERR_CHAT_CLOSED' USING ERRCODE = 'P0001';
  END IF;

  -- Every kind of message has to carry the thing that makes it that kind.
  IF (p_type = 'text' AND v_body IS NULL)
     OR (p_type IN ('image', 'voice_note') AND p_media_path IS NULL)
     OR (p_type = 'location' AND (p_lat IS NULL OR p_lng IS NULL))
     OR (p_type = 'offer_card' AND p_offer_id IS NULL)
     OR (p_type = 'system') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  -- A picture or a voice note is a file the sender uploaded into this job's folder of
  -- `chat-media`, the folder that bucket's policies read; no other kind carries a file.
  IF p_type IN ('image', 'voice_note') THEN
    IF private.path_request_id(p_media_path) IS DISTINCT FROM p_request_id THEN
      RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM storage.objects o
                   WHERE o.bucket_id = 'chat-media' AND o.name = p_media_path) THEN
      RAISE EXCEPTION 'ERR_UPLOAD_NOT_FOUND' USING ERRCODE = 'P0001';
    END IF;
  ELSIF p_media_path IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  PERFORM private.assert_lat_lng(p_lat, p_lng);
  IF p_offer_id IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM public.offers o
                     WHERE o.id = p_offer_id AND o.request_id = p_request_id) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  -- The conversation appears with the first message rather than at assignment: one row, written
  -- when there is something to put in it.
  SELECT c.id INTO v_conv FROM public.conversations c WHERE c.request_id = p_request_id;
  IF NOT FOUND THEN
    INSERT INTO public.conversations (request_id) VALUES (p_request_id)
    ON CONFLICT (request_id) DO UPDATE SET request_id = excluded.request_id
    RETURNING id INTO v_conv;
  END IF;

  INSERT INTO public.messages (conversation_id, sender_id, type, body, media_path, offer_id,
                               location)
  VALUES (v_conv, v_uid, p_type, v_body, p_media_path, p_offer_id,
          CASE WHEN p_lat IS NULL OR p_lng IS NULL THEN NULL
               ELSE extensions.ST_SetSRID(extensions.ST_MakePoint(p_lng, p_lat), 4326)::extensions.geography END)
  RETURNING id INTO v_id;

  PERFORM private.emit_event('request', p_request_id::text, 'chat.message',
    jsonb_build_object('message_id', v_id, 'conversation_id', v_conv, 'sender_id', v_uid,
                       'type', p_type));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('message_id', v_id, 'conversation_id', v_conv));
  RETURN v_id;
END $$;
