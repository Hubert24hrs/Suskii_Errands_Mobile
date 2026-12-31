-- One more kind of notice: somebody in Meet asks something of you (Tag along, 20261230220100). It has
-- its own file because a new value of a type cannot be used in the step that adds it. The settings
-- page has counted this kind with likes and winks since Meet v5 (`private.notification_category`).
ALTER TYPE public.notification_kind ADD VALUE IF NOT EXISTS 'meet_request';
