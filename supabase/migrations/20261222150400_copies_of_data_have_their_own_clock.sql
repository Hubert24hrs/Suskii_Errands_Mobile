-- Copies of personal data are sent once a week and promised within 30 days (RB-01, privacy policy
-- section 13). On the 24 hours of the other queues the alarm would stand open for most of every
-- week, and an alarm that is open cannot say that a support ticket is late. Eight days is one
-- weekly look that did not happen.
INSERT INTO public.remote_config (key, country_code, value, client_visible)
VALUES ('ops.export_alarm_hours', NULL, '192', false)
ON CONFLICT (key, country_code) DO NOTHING;
