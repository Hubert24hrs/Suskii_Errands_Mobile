#!/usr/bin/env bash
# End-to-end proof that two people liking each other at the same moment make exactly one match
# (20261126120400, design §4.2 meet_swipe, contracts/v1/state-machines/meet_match.json's first
# invariant): six likes from each side are fired at once through the real API, and afterwards
# there is one live match for the pair, every answer that says "matched" names it, and each person
# was told once. pgTAP cannot show this: one transaction cannot race itself. The pair advisory lock
# in `meet_swipe` is what makes it hold; the partial unique index is the backstop.
#
# Requires: API_URL, SECRET_KEY (service role) and ANON_KEY from `supabase status -o env`, DB_URL
# (the same, defaulting to the CLI's local database); curl, jq, psql. Puts the flags back as they were.
set -euo pipefail

: "${API_URL:?API_URL is required}"
: "${SECRET_KEY:?SECRET_KEY is required}"
ANON_KEY="${ANON_KEY:-${PUBLISHABLE_KEY:-}}"
: "${ANON_KEY:?ANON_KEY or PUBLISHABLE_KEY is required}"
DB_URL="${DB_URL:-postgresql://postgres:postgres@127.0.0.1:54322/postgres}"

tmp="$(mktemp -d)"
failures=0
per_side=6
password="meet-swipe-e2e-$RANDOM-$RANDOM"
service=(-H "apikey: $SECRET_KEY" -H "Authorization: Bearer $SECRET_KEY")

check() { # description, actual, expected
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', expected '$3'"; failures=$((failures + 1)); fi
}

sql() { psql "$DB_URL" -X -q -At -v ON_ERROR_STOP=1 -c "$1"; }

new_user() { # email prefix -> "<user_id> <access_token>"
  local email="$1-$RANDOM@suskii.test" id token
  id="$(curl -sSf "${service[@]}" -H "Content-Type: application/json" \
    -d "$(jq -n --arg e "$email" --arg p "$password" '{email:$e,password:$p,email_confirm:true}')" \
    "$API_URL/auth/v1/admin/users" | jq -r .id)"
  token="$(curl -sSf -H "apikey: $ANON_KEY" -H "Content-Type: application/json" \
    -d "$(jq -n --arg e "$email" --arg p "$password" '{email:$e,password:$p}')" \
    "$API_URL/auth/v1/token?grant_type=password" | jq -r .access_token)"
  echo "$id $token"
}

rpc() { # bearer, name, body -> body
  curl -sS -H "apikey: $ANON_KEY" -H "Authorization: Bearer $1" -H "Content-Type: application/json" \
    -d "$3" "$API_URL/rest/v1/rpc/$2"
}

# meet.v5 for testers only (the release plan's first step) and meet.discovery on; put back after.
flags_before="$(sql "SELECT coalesce(jsonb_object_agg(key, jsonb_build_object('enabled', enabled,
                       'payload', payload)), '{}') FROM public.feature_flags
                     WHERE key IN ('meet.v5', 'meet.discovery') AND country_code IS NULL")"
restore() {
  sql "UPDATE public.feature_flags f
       SET enabled = (b.v ->> 'enabled')::boolean, payload = b.v -> 'payload'
       FROM jsonb_each('$flags_before'::jsonb) b (k, v)
       WHERE f.key = b.k AND f.country_code IS NULL" || true
  rm -rf "$tmp"
}
trap restore EXIT
sql "UPDATE public.feature_flags SET enabled = true, payload = '{\"testers_only\": true}'
     WHERE key = 'meet.v5' AND country_code IS NULL;
     UPDATE public.feature_flags SET enabled = true WHERE key = 'meet.discovery' AND country_code IS NULL"

read -r ada ada_token <<< "$(new_user meet-swipe-ada)"
read -r bayo bayo_token <<< "$(new_user meet-swipe-bayo)"

# Two eligible testers a few hundred metres apart in Lagos, each with one approved photo (a
# person's review, written directly here) and an active, discoverable profile.
sql "UPDATE public.profiles SET country_code = 'NG' WHERE user_id IN ('$ada', '$bayo');
     INSERT INTO private.meet_testers (user_id) VALUES ('$ada'), ('$bayo');
     INSERT INTO public.meet_eligibility (user_id, status, birth_date, guidelines_version)
     VALUES ('$ada', 'eligible', '1995-03-03', private.meet_guidelines_version()),
            ('$bayo', 'eligible', '1994-01-15', private.meet_guidelines_version())" > /dev/null
member() { # user id, first name, lat, lng -> profile id
  local profile photo
  profile="$(sql "WITH p AS (
         INSERT INTO public.meet_profiles (user_id, country_code, first_name, area_geohash, area_point,
                                           area_set_at)
         SELECT '$1', 'NG', '$2', g.cell,
                extensions.ST_SetSRID(extensions.ST_PointFromGeoHash(g.cell), 4326)::extensions.geography,
                now()
         FROM (SELECT extensions.ST_GeoHash(extensions.ST_SetSRID(
                        extensions.ST_MakePoint($4, $3), 4326), 5) AS cell) g
         RETURNING id)
       SELECT id FROM p")"
  photo="$(sql "SELECT gen_random_uuid()")"
  sql "INSERT INTO public.meet_photos (id, profile_id, position, media_path, thumb_path, sha256, width,
                                       height, mime, status)
       VALUES ('$photo', '$profile', 0, '$profile/p/$photo.jpg', '$profile/pt/$photo.jpg',
               sha256('$photo'::text::bytea), 1080, 1350, 'image/jpeg', 'approved');
       SELECT private.meet_refresh_profile('$profile');
       UPDATE public.meet_profiles SET discoverable = true WHERE id = '$profile'" > /dev/null
  echo "$profile"
}
ada_profile="$(member "$ada" Ada 6.4281 3.4219)"
bayo_profile="$(member "$bayo" Bayo 6.4300 3.4230)"

check "Bayo is in Ada's daily set" \
  "$(rpc "$ada_token" meet_daily_set '{}' | jq --arg p "$bayo_profile" '[.[] | select(.profile_id == $p)] | length')" "1"
check "and Ada in Bayo's" \
  "$(rpc "$bayo_token" meet_daily_set '{}' | jq --arg p "$ada_profile" '[.[] | select(.profile_id == $p)] | length')" "1"

# Twelve likes at once: six from each side, each with its own idempotency key.
for i in $(seq 1 "$per_side"); do
  rpc "$ada_token" meet_swipe "$(jq -n --arg p "$bayo_profile" --arg k "e2e-meet-swipe-ada-$(printf %06d "$i")-$RANDOM" \
    '{p_idempotency_key:$k, p_profile_id:$p, p_action:"like"}')" > "$tmp/ada-$i.json" &
  rpc "$bayo_token" meet_swipe "$(jq -n --arg p "$ada_profile" --arg k "e2e-meet-swipe-bayo-$(printf %06d "$i")-$RANDOM" \
    '{p_idempotency_key:$k, p_profile_id:$p, p_action:"like"}')" > "$tmp/bayo-$i.json" &
done
wait

errors="$(cat "$tmp"/*.json | jq -s '[.[] | select(.code != null or .message != null)] | length')"
matched="$(cat "$tmp"/*.json | jq -s '[.[] | select(.matched == true)] | length')"
named="$(cat "$tmp"/*.json | jq -rs '[.[] | select(.matched == true) | .match_id] | unique | length')"
check "every like got an answer, none an error" "$errors" "0"
check "at least the second side's likes say matched" "$([ "$matched" -ge 1 ] && echo yes || echo "no ($matched)")" "yes"
check "and every answer that says matched names the same match" "$named" "1"
check "exactly one live match for the pair" \
  "$(sql "SELECT count(*) FROM public.meet_matches
          WHERE profile_low = least('$ada_profile'::uuid, '$bayo_profile'::uuid)
            AND profile_high = greatest('$ada_profile'::uuid, '$bayo_profile'::uuid)")" "1"
check "it is pending, with its 24-hour timer" \
  "$(sql "SELECT status || ' ' || (expires_at - matched_at = make_interval(hours =>
                  coalesce(private.remote_config_int('meet.match.ttl_hours'), 24)))::text
          FROM public.meet_matches
          WHERE profile_low = least('$ada_profile'::uuid, '$bayo_profile'::uuid)
            AND profile_high = greatest('$ada_profile'::uuid, '$bayo_profile'::uuid)")" "pending true"
check "each person was told once" \
  "$(sql "SELECT string_agg(n::text, ',' ORDER BY n) FROM (
            SELECT count(*) AS n FROM public.notifications
            WHERE kind = 'meet_match' AND user_id IN ('$ada', '$bayo') GROUP BY user_id) c")" "1,1"
check "and each like was counted once against the day's allowance" \
  "$(sql "SELECT string_agg(likes::text, ',') FROM public.meet_daily_counters
          WHERE user_id IN ('$ada', '$bayo')")" "1,1"

[ "$failures" -eq 0 ] || { echo "$failures check(s) failed"; exit 1; }
echo "meet swipe end to end: all checks passed"
