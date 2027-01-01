# health?scope=cost and health?scope=security (security pass 2026-12-18; RL.12, AI.8, FINDINGS §12),
# and below them the money and queue alarms.
# Built like the SOS alarm in main.tf, for the same reasons: each has its own check and policy, so
# neither can block the deploy smoke test, which reads the default scope; three regions, and two of
# three failing pages, so one flaky checker does not. What each check means and what to do about it
# is RB-01, "Cost and security alarms". Apply this only after migration 20261222120510 and the
# health function that answers these scopes have reached the project it probes, or the alerts
# open on their first probe. Where an environment has to be applied before that, `scoped_alarms`
# must be false there (`SCOPED_ALARMS` on `infra-<env>`; unset, it is true): production while it
# still probes the testers' backend, which is never migrated and answers 400 to these scopes
# (RB-08, Cut-over, Phase B).
#
# Each probe is an Edge Function call: at the default 900 s from three regions, about 8,640 a month
# per alarm.

locals {
  scoped_alarms = local.uptime_checks && var.scoped_alarms
}

resource "google_monitoring_uptime_check_config" "cost_alarm" {
  count            = local.scoped_alarms ? 1 : 0
  project          = var.project_id
  display_name     = "suskii-${var.environment}-cost-alarm"
  timeout          = "10s"
  period           = var.cost_alarm_period
  selected_regions = ["EUROPE", "SOUTH_AMERICA", "USA_VIRGINIA"]

  http_check {
    path           = "/functions/v1/health?scope=cost"
    port           = 443
    use_ssl        = true
    validate_ssl   = true
    request_method = "GET"
    mask_headers   = true
    headers = {
      apikey = var.health_check_api_key
    }
    accepted_response_status_codes {
      status_class = "STATUS_CLASS_2XX"
    }
  }

  monitored_resource {
    type = "uptime_url"
    labels = {
      project_id = var.project_id
      host       = "${var.supabase_project_ref}.supabase.co"
    }
  }

  lifecycle {
    create_before_destroy = true
  }

  depends_on = [google_project_service.apis]
}

resource "google_monitoring_alert_policy" "cost_alarm" {
  count                 = local.scoped_alarms ? 1 : 0
  project               = var.project_id
  display_name          = "suskii-${var.environment}: cost alarm"
  combiner              = "OR"
  severity              = "WARNING"
  notification_channels = [for c in google_monitoring_notification_channel.email : c.id]

  conditions {
    display_name = "AI spend, geocoding or auth email past its threshold"
    condition_threshold {
      filter          = "metric.type=\"monitoring.googleapis.com/uptime_check/check_passed\" AND metric.label.check_id=\"${google_monitoring_uptime_check_config.cost_alarm[0].uptime_check_id}\" AND resource.type=\"uptime_url\""
      duration        = "0s"
      comparison      = "COMPARISON_GT"
      threshold_value = 1
      aggregations {
        alignment_period     = var.cost_alarm_period
        per_series_aligner   = "ALIGN_NEXT_OLDER"
        cross_series_reducer = "REDUCE_COUNT_FALSE"
        group_by_fields      = ["resource.label.*"]
      }
    }
  }

  alert_strategy {
    auto_close = "3600s"
  }

  documentation {
    mime_type = "text/markdown"
    content   = "**Spend is past an alarm threshold.** `GET /functions/v1/health?scope=cost` with the `monitoring` key says which check: `ai_spend` (share of the day's or the month's `ai.budget`; at 100% the concierge stops for everybody), `geocode` (share of the platform's daily geocoding ceiling; at 100% address search stops) or `auth_emails` (accounts sent an auth email in the last hour). RB-01, *Cost and security alarms*, says what to do for each. It clears when the check does, and while it is open it cannot page again: fix the cause, or move the threshold on purpose, so the next problem can page. A body of `{\"status\":\"fail\",\"reason\":\"unreachable\"}` means the alarm itself could not run: check the health function and the database (RB-01). An HTTP 400 means the health function there predates this scope: deploy the backend before applying this (RB-14)."
  }
}

resource "google_monitoring_uptime_check_config" "security_alarm" {
  count            = local.scoped_alarms ? 1 : 0
  project          = var.project_id
  display_name     = "suskii-${var.environment}-security-alarm"
  timeout          = "10s"
  period           = var.security_alarm_period
  selected_regions = ["EUROPE", "SOUTH_AMERICA", "USA_VIRGINIA"]

  http_check {
    path           = "/functions/v1/health?scope=security"
    port           = 443
    use_ssl        = true
    validate_ssl   = true
    request_method = "GET"
    mask_headers   = true
    headers = {
      apikey = var.health_check_api_key
    }
    accepted_response_status_codes {
      status_class = "STATUS_CLASS_2XX"
    }
  }

  monitored_resource {
    type = "uptime_url"
    labels = {
      project_id = var.project_id
      host       = "${var.supabase_project_ref}.supabase.co"
    }
  }

  lifecycle {
    create_before_destroy = true
  }

  depends_on = [google_project_service.apis]
}

resource "google_monitoring_alert_policy" "security_alarm" {
  count                 = local.scoped_alarms ? 1 : 0
  project               = var.project_id
  display_name          = "suskii-${var.environment}: security alarm"
  combiner              = "OR"
  severity              = "ERROR"
  notification_channels = [for c in google_monitoring_notification_channel.email : c.id]

  conditions {
    display_name = "Refused webhooks, fraud flags or failed device integrity past their thresholds"
    condition_threshold {
      filter          = "metric.type=\"monitoring.googleapis.com/uptime_check/check_passed\" AND metric.label.check_id=\"${google_monitoring_uptime_check_config.security_alarm[0].uptime_check_id}\" AND resource.type=\"uptime_url\""
      duration        = "0s"
      comparison      = "COMPARISON_GT"
      threshold_value = 1
      aggregations {
        alignment_period     = var.security_alarm_period
        per_series_aligner   = "ALIGN_NEXT_OLDER"
        cross_series_reducer = "REDUCE_COUNT_FALSE"
        group_by_fields      = ["resource.label.*"]
      }
    }
  }

  alert_strategy {
    auto_close = "3600s"
  }

  documentation {
    mime_type = "text/markdown"
    content   = "**Something security-relevant is happening faster than usual.** `GET /functions/v1/health?scope=security` with the `monitoring` key gives counts over the last `window_minutes`: `webhook_signatures` (refused webhook signatures, by gateway: forgery, or our webhook secret out of step with the gateway's), `fraud_flags` (new flags, by rule: the risk queue) or `device_integrity` (accounts newly failing the device check: an attack, or the verifier failing for everybody); and, over the last day, `webhook_secret` (webhooks refused since the gateway last accepted one: on a quiet platform, our webhook secret out of step with the gateway's; RB-02, Resolution E). RB-01, *Cost and security alarms*, says what to do for each. Counts only: no account is named, so look in the admin console. A body of `{\"status\":\"fail\",\"reason\":\"unreachable\"}` means the alarm itself could not run (RB-01). An HTTP 400 means the health function there predates this scope: deploy the backend before applying this (RB-14)."
  }
}

# The money alarm. Stalled paid jobs (ADR-0056, OD-75): fails while a paid job has made no status
# change for 48 hours and support has neither checked it nor opened a review on it. Stuck payouts
# (ADR-0057): fails while a payout has waited 24 hours on the gateway and finance has not checked it.
# Overdue disputes (ADR-0058): fails while a dispute is an hour past the later of its SLA and either
# side's evidence window. Level-triggered, so it stays red until each one has somebody's decision on
# it.
resource "google_monitoring_uptime_check_config" "money_alarm" {
  count            = local.scoped_alarms ? 1 : 0
  project          = var.project_id
  display_name     = "suskii-${var.environment}-money-alarm"
  timeout          = "10s"
  period           = var.money_alarm_period
  selected_regions = ["EUROPE", "SOUTH_AMERICA", "USA_VIRGINIA"]

  http_check {
    path           = "/functions/v1/health?scope=money"
    port           = 443
    use_ssl        = true
    validate_ssl   = true
    request_method = "GET"
    mask_headers   = true
    headers = {
      apikey = var.health_check_api_key
    }
    accepted_response_status_codes {
      status_class = "STATUS_CLASS_2XX"
    }
  }

  monitored_resource {
    type = "uptime_url"
    labels = {
      project_id = var.project_id
      host       = "${var.supabase_project_ref}.supabase.co"
    }
  }

  lifecycle {
    create_before_destroy = true
  }

  depends_on = [google_project_service.apis]
}

resource "google_monitoring_alert_policy" "money_alarm" {
  count                 = local.scoped_alarms ? 1 : 0
  project               = var.project_id
  display_name          = "suskii-${var.environment}: money alarm"
  combiner              = "OR"
  severity              = "ERROR"
  notification_channels = [for c in google_monitoring_notification_channel.email : c.id]

  conditions {
    display_name = "A paid job, a payment, a payout, a refund or a dispute has stopped moving"
    condition_threshold {
      filter          = "metric.type=\"monitoring.googleapis.com/uptime_check/check_passed\" AND metric.label.check_id=\"${google_monitoring_uptime_check_config.money_alarm[0].uptime_check_id}\" AND resource.type=\"uptime_url\""
      duration        = "0s"
      comparison      = "COMPARISON_GT"
      threshold_value = 1
      aggregations {
        alignment_period     = var.money_alarm_period
        per_series_aligner   = "ALIGN_NEXT_OLDER"
        cross_series_reducer = "REDUCE_COUNT_FALSE"
        group_by_fields      = ["resource.label.*"]
      }
    }
  }

  # One incident stands for every problem with money, and an open one sends nothing when a second problem
  # joins it (audit 2026-12-19, B.2). So its email comes again every day until nothing is open.
  alert_strategy {
    auto_close = "3600s"
    notification_channel_strategy {
      notification_channel_names = [for c in google_monitoring_notification_channel.email : c.name]
      renotify_interval          = "86400s"
    }
  }

  documentation {
    mime_type = "text/markdown"
    content   = "**Money is not moving.** `GET /functions/v1/health?scope=money` with the `monitoring` key says what, under `checks`, each with how many and `oldest_hours`. `stalled_paid_jobs`: a paid job has made no progress for 48 hours, so the customer's money is held and nothing moves. Support deals with each one (RB-02, *Stalled paid jobs*): call both sides, then either record that the job is in fact moving or open a review, which a dispute officer decides. `stuck_payouts`: a payout has waited 24 hours on the gateway. Finance looks each transfer up on the gateway's dashboard and records what it said (RB-04, *Payout stuck at the gateway*). Never fail a stuck payout by hand: a transfer the gateway has accepted can still complete. `held_payouts`: the gateway refused a payout, and staff decide what happens to it (RB-04, *Payout held for staff*). `payouts_paid_after_end`: the gateway paid a payout that had ended here, so a provider may be paid twice: deal with it today (RB-04, *A payout paid after it had ended*). `payouts_by_hand`: a payout that a person has to make, or an account that a person has to check before one can be made, has waited 12 hours (RB-04, *Paying providers by hand*). `payouts_waiting_for_balance`: a payout has waited 24 hours for our balance (RB-04, *The balance is too low*). `refunds_waiting`: a refund waits for our balance or for something of ours to be put right, and goes by itself after that (RB-02, *A refund the gateway refused*). `unbooked_payments`: money came in and is not in the books, most often because a customer paid twice on one payment page. Finance looks today, in the console under *Finance*, *Payment exceptions*, returns it at the gateway and tells the customer (RB-03, *Payment exceptions*). `overdue_disputes`: a dispute is past its deadline, with the job's money held until an officer decides: work the queue, oldest deadline first (RB-02, *Disputes*). The alarm clears when each one has had its decision. While it is open, a second problem sends no email of its own: this one is sent again every day, so read every check each time. Counts only: nothing is named, so look in the admin console. A body of `{\"status\":\"fail\",\"reason\":\"unreachable\"}` means the alarm itself could not run (RB-01). An HTTP 400 means the health function there predates this scope: deploy the backend before applying this (RB-14)."
  }
}

# The queue alarm. Fails while something has waited for staff longer than `ops.queue_alarm_hours` (24):
# an unanswered ticket, an ID or business check, a Meet selfie, a withdrawal to approve, a copy of
# somebody's data to send, or a report. Apart from the money alarm on purpose: an alert that is open
# cannot page again, and a ticket left over a weekend must not keep a held payout quiet.
resource "google_monitoring_uptime_check_config" "queue_alarm" {
  count            = local.scoped_alarms ? 1 : 0
  project          = var.project_id
  display_name     = "suskii-${var.environment}-queue-alarm"
  timeout          = "10s"
  period           = var.queue_alarm_period
  selected_regions = ["EUROPE", "SOUTH_AMERICA", "USA_VIRGINIA"]

  http_check {
    path           = "/functions/v1/health?scope=queues"
    port           = 443
    use_ssl        = true
    validate_ssl   = true
    request_method = "GET"
    mask_headers   = true
    headers = {
      apikey = var.health_check_api_key
    }
    accepted_response_status_codes {
      status_class = "STATUS_CLASS_2XX"
    }
  }

  monitored_resource {
    type = "uptime_url"
    labels = {
      project_id = var.project_id
      host       = "${var.supabase_project_ref}.supabase.co"
    }
  }

  lifecycle {
    create_before_destroy = true
  }

  depends_on = [google_project_service.apis]
}

resource "google_monitoring_alert_policy" "queue_alarm" {
  count                 = local.scoped_alarms ? 1 : 0
  project               = var.project_id
  display_name          = "suskii-${var.environment}: work waiting for staff"
  combiner              = "OR"
  severity              = "WARNING"
  notification_channels = [for c in google_monitoring_notification_channel.email : c.id]

  conditions {
    display_name = "A ticket, a check, a withdrawal, a report or a copy of data has waited too long"
    condition_threshold {
      filter          = "metric.type=\"monitoring.googleapis.com/uptime_check/check_passed\" AND metric.label.check_id=\"${google_monitoring_uptime_check_config.queue_alarm[0].uptime_check_id}\" AND resource.type=\"uptime_url\""
      duration        = "0s"
      comparison      = "COMPARISON_GT"
      threshold_value = 1
      aggregations {
        alignment_period     = var.queue_alarm_period
        per_series_aligner   = "ALIGN_NEXT_OLDER"
        cross_series_reducer = "REDUCE_COUNT_FALSE"
        group_by_fields      = ["resource.label.*"]
      }
    }
  }

  # As for money: an open incident sends nothing when something else joins it, so it comes again daily.
  alert_strategy {
    auto_close = "3600s"
    notification_channel_strategy {
      notification_channel_names = [for c in google_monitoring_notification_channel.email : c.name]
      renotify_interval          = "86400s"
    }
  }

  documentation {
    mime_type = "text/markdown"
    content   = "**Something has waited for staff for more than a day.** `GET /functions/v1/health?scope=queues` with the `monitoring` key says what, under `checks`: `tickets` (support tickets nobody has answered), `id_checks` (ID documents and businesses to check), `withdrawals` (to approve), `exports` (copies of personal data to send), `reports` (about people), `meet_reports` and `meet_selfies` (selfies for the blue tick, to check). Each says how many wait (`waiting`), how many have waited too long (`late`) and for how long the oldest has (`oldest_hours`). Open the console's Dashboard: each queue has a card there and opens its page, except the copies of personal data, which RB-01 explains. The oldest first. An ID number with no photo of the ID is not counted: it waits for the person, not for staff. The alarm clears when nothing is late. While it is open, something new that is late sends no email of its own: this one is sent again every day, so look at every card each time. Not an outage. Counts only: nobody is named. A body of `{\"status\":\"fail\",\"reason\":\"unreachable\"}` means the alarm itself could not run (RB-01). An HTTP 400 means the health function there predates this scope: deploy the backend before applying this (RB-14)."
  }
}
