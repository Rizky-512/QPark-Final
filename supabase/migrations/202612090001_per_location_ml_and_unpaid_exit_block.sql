begin;

-- 1. Per-location ML Analytics & Forecasting (isolates each mall's traffic & capacity)
-- 2. Matching qpark_ai_claim capacity so Gemini AI explanation stays synced per location
-- 3. Plate-level blacklist (`qpark_blocked_plates`) & `POST /api/officer/flag-unpaid-exit`
--    to close free-flow unpaid escape loopholes even for unregistered vehicles.

create table if not exists public.qpark_blocked_plates (
  plate text primary key,
  session_id text,
  location_id text,
  location_name text,
  amount integer not null default 0,
  reason text not null default 'Keluar tanpa melunasi tagihan (Free-Flow).',
  created_at timestamptz not null default now(),
  cleared_at timestamptz
);
alter table public.qpark_blocked_plates enable row level security;
revoke all on public.qpark_blocked_plates from anon, authenticated;

-- Update qpark_ai_claim to return the staff's location capacity (matching per-location analytics)
create or replace function public.qpark_ai_claim(p_token text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  actor uuid;
  moment timestamptz := clock_timestamp();
  loc_cap integer;
  fallback_cap integer;
begin
  actor := public.qpark_staff_for_token(p_token, moment, true);
  insert into public.qpark_ai_usage(staff_id, requested_at) values(actor, moment)
  on conflict(staff_id) do update set requested_at = excluded.requested_at
    where public.qpark_ai_usage.requested_at < moment - interval '1 minute';
  if not found then
    perform public.qpark_fail('Tunggu satu menit sebelum mencoba lagi.', 'rate_limit', 429);
  end if;

  select (l.car_capacity + l.motor_capacity) into loc_cap
  from public.qpark_staff s
  join public.qpark_locations l on l.id = coalesce(s.location_id, 'LOC-DEFAULT')
  where s.id = actor;

  select capacity into fallback_cap from public.qpark_settings where singleton;
  return jsonb_build_object('capacity', coalesce(loc_cap, fallback_cap, 40));
end;
$$;
revoke all on function public.qpark_ai_claim(text) from public, anon, authenticated;
grant execute on function public.qpark_ai_claim(text) to service_role;

-- Per-location analytics & ML forecast samples
create or replace function public.qpark_analytics_for_location(
  p_query jsonb,
  p_now timestamptz,
  p_location_id text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  today date := (p_now at time zone 'Asia/Jakarta')::date;
  first_day date := coalesce(nullif(p_query->>'from', '')::date, today - 6);
  last_day date := coalesce(nullif(p_query->>'to', '')::date, today);
  start_at timestamptz;
  end_at timestamptz;
  loc_id text := coalesce(nullif(p_location_id, ''), 'LOC-DEFAULT');
  loc_name text;
  loc_cap integer;
  fallback_cap integer;
  arrivals integer;
  completed integer;
  mean_minutes numeric;
  median_minutes numeric;
  cars integer;
  motors integer;
  peak integer;
  qr_count integer;
  qr_amount bigint;
  manual_count integer;
  manual_amount bigint;
  daily jsonb;
  hourly jsonb;
  weekdays jsonb;
  heatmap jsonb;
  forecast jsonb;
  cov_start timestamptz;
begin
  if first_day > last_day or last_day > today or last_day - first_day >= 366 then
    perform public.qpark_fail('Pilih periode valid, maksimal 366 hari dan tidak melewati hari ini.', 'period', 400);
  end if;
  start_at := (first_day::text || ' 00:00:00+07')::timestamptz;
  end_at := least(((last_day + 1)::text || ' 00:00:00+07')::timestamptz, p_now);

  select name, (car_capacity + motor_capacity) into loc_name, loc_cap
  from public.qpark_locations where id = loc_id;
  select capacity, started_at into fallback_cap, cov_start from public.qpark_settings where singleton;
  loc_cap := greatest(1, coalesce(loc_cap, fallback_cap, 40));
  loc_name := coalesce(loc_name, loc_id);

  select count(*), count(*) filter(where state = 'COMPLETED'),
    round(avg(extract(epoch from (exited_at - entered_at)) / 60) filter(where state = 'COMPLETED'), 2),
    round(percentile_cont(.5) within group(order by extract(epoch from (exited_at - entered_at)) / 60) filter(where state = 'COMPLETED')::numeric, 2),
    count(*) filter(where vehicle_type = 'MOBIL'), count(*) filter(where vehicle_type = 'MOTOR')
  into arrivals, completed, mean_minutes, median_minutes, cars, motors
  from public.qpark_parking_sessions
  where location_id = loc_id and entered_at >= start_at and entered_at < end_at;

  select count(*) filter(where i.payment_method in ('QR_SIMULASI', 'EWALLET', 'KASIR')),
    coalesce(sum(i.amount) filter(where i.payment_method in ('QR_SIMULASI', 'EWALLET', 'KASIR')), 0),
    count(*) filter(where i.payment_method = 'MANUAL'),
    coalesce(sum(i.amount) filter(where i.payment_method = 'MANUAL'), 0)
  into qr_count, qr_amount, manual_count, manual_amount
  from public.qpark_invoices i
  join public.qpark_parking_sessions s on s.id = i.session_id
  where s.location_id = loc_id and i.state = 'PAID' and i.paid_at >= start_at and i.paid_at < end_at;

  select coalesce(jsonb_agg(jsonb_build_object(
    'date', d::text,
    'arrivals', (select count(*) from public.qpark_parking_sessions s where s.location_id = loc_id and (s.entered_at at time zone 'Asia/Jakarta')::date = d),
    'observed_hours', null, 'avg_occupied', null, 'occupancy_pct', null
  ) order by d), '[]'::jsonb) into daily from generate_series(first_day, last_day, '1 day') d;

  select jsonb_agg(jsonb_build_object(
    'hour', h,
    'arrivals', (select count(*) from public.qpark_parking_sessions s where s.location_id = loc_id and s.entered_at >= start_at and s.entered_at < end_at and extract(hour from s.entered_at at time zone 'Asia/Jakarta') = h),
    'observed_hours', null, 'avg_occupied', null, 'occupancy_pct', null
  ) order by h) into hourly from generate_series(0, 23) h;

  select jsonb_agg(jsonb_build_object(
    'day', d, 'label', (array['Senin', 'Selasa', 'Rabu', 'Kamis', 'Jumat', 'Sabtu', 'Minggu'])[d + 1],
    'arrivals', (select count(*) from public.qpark_parking_sessions s where s.location_id = loc_id and s.entered_at >= start_at and s.entered_at < end_at and extract(isodow from s.entered_at at time zone 'Asia/Jakarta') - 1 = d),
    'observed_hours', null, 'avg_occupied', null, 'occupancy_pct', null
  ) order by d) into weekdays from generate_series(0, 6) d;

  select jsonb_agg(jsonb_build_object('day', d, 'hour', h, 'arrivals', 0, 'observed_hours', null, 'avg_occupied', null, 'occupancy_pct', null) order by d, h)
  into heatmap from generate_series(0, 6) d cross join generate_series(0, 23) h;

  select count(*) into peak from public.qpark_parking_sessions where location_id = loc_id and state <> 'COMPLETED';

  with settings as (
    select loc_cap as capacity,
      greatest(
        coalesce((select min(entered_at) from public.qpark_parking_sessions where location_id = loc_id), p_now - interval '14 days'),
        p_now - interval '56 days'
      ) as since
  ), initial as (
    select count(*) as n from public.qpark_parking_sessions s cross join settings c
    where s.location_id = loc_id and s.entered_at <= c.since and (s.exited_at is null or s.exited_at > c.since)
  ), events as (
    select s.entered_at as t, 1 as da, 0 as dd, false as is_grid
    from public.qpark_parking_sessions s cross join settings c
    where s.location_id = loc_id and s.entered_at > c.since and s.entered_at <= p_now
    union all
    select s.exited_at, 0, 1, false
    from public.qpark_parking_sessions s cross join settings c
    where s.location_id = loc_id and s.exited_at > c.since and s.exited_at <= p_now
    union all
    select g.t, 0, 0, true from settings c
    cross join lateral generate_series(c.since, p_now, interval '15 minutes') as g(t)
  ), timeline as (
    select e.t, sum(e.da) as da, sum(e.dd) as dd, bool_or(e.is_grid) as is_grid
    from events e group by e.t
  ), running as (
    select t.t, t.is_grid,
      sum(t.da) over(order by t.t rows unbounded preceding) as a,
      sum(t.dd) over(order by t.t rows unbounded preceding) as d
    from timeline t
  ), grid_counts as (
    select r.t, i.n + r.a - r.d as n, r.a, r.d from running r cross join initial i
    where r.is_grid
  ), observations as (
    select g.t, g.n, lead(g.n, 2) over w as future_n,
      g.a - lag(g.a, 2) over w as arrivals, g.d - lag(g.d, 2) over w as departures
    from grid_counts g window w as (order by g.t)
  ) select jsonb_build_object(
    'version', 2,
    'capacity', settings.capacity,
    'location_id', loc_id,
    'location_name', loc_name,
    'current', (select count(*) from public.qpark_parking_sessions s where s.location_id = loc_id and s.entered_at <= p_now and (s.exited_at is null or s.exited_at > p_now)),
    'target_time', public.qpark_epoch(p_now + interval '30 minutes'),
    'live', jsonb_build_array(
      (select count(*) from public.qpark_parking_sessions s where s.location_id = loc_id and s.entered_at <= p_now and (s.exited_at is null or s.exited_at > p_now)),
      (select count(*) from public.qpark_parking_sessions s where s.location_id = loc_id and s.entered_at > p_now - interval '30 minutes' and s.entered_at <= p_now),
      (select count(*) from public.qpark_parking_sessions s where s.location_id = loc_id and s.exited_at > p_now - interval '30 minutes' and s.exited_at <= p_now),
      public.qpark_epoch(p_now)),
    'samples', coalesce((select jsonb_agg(jsonb_build_array(o.n, o.future_n, o.arrivals, o.departures, public.qpark_epoch(o.t)) order by o.t) from observations o where o.arrivals is not null and o.future_n is not null), '[]'::jsonb)
  ) into forecast from settings;

  return jsonb_build_object(
    'location_id', loc_id,
    'location_name', loc_name,
    'forecast', forecast,
    'from_date', first_day::text, 'to_date', last_day::text, 'timezone', 'Asia/Jakarta',
    'coverage_start', public.qpark_epoch(cov_start),
    'coverage_end', public.qpark_epoch(end_at), 'arrivals', arrivals, 'completed_count', completed,
    'excluded_active_count', arrivals - completed, 'mean_minutes', mean_minutes, 'median_minutes', median_minutes,
    'vehicles', jsonb_build_object('MOBIL', cars, 'MOTOR', motors),
    'payments', jsonb_build_object(
      'QR_SIMULASI', jsonb_build_object('count', qr_count, 'amount', qr_amount),
      'MANUAL', jsonb_build_object('count', manual_count, 'amount', manual_amount)
    ),
    'daily', daily, 'hourly', hourly, 'weekdays', weekdays, 'heatmap', heatmap,
    'occupancy_pct', null, 'avg_occupied', null, 'peak_occupied', peak, 'busiest', null
  );
exception when invalid_text_representation then
  perform public.qpark_fail('Pilih periode valid, maksimal 366 hari dan tidak melewati hari ini.', 'period', 400);
  return null;
end;
$$;
revoke all on function public.qpark_analytics_for_location(jsonb, timestamptz, text) from public, anon, authenticated;

-- Idempotently wrap qpark_request -> qpark_request_v10
do $$
begin
  if to_regprocedure('public.qpark_request_v10(text,text,jsonb,jsonb,text)') is null then
    alter function public.qpark_request(text, text, jsonb, jsonb, text)
      rename to qpark_request_v10;
    revoke all on function public.qpark_request_v10(text, text, jsonb, jsonb, text) from public, anon, authenticated;
  end if;
end $$;

create or replace function public.qpark_request(
  p_method text,
  p_path text,
  p_query jsonb default '{}'::jsonb,
  p_body jsonb default '{}'::jsonb,
  p_token text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  moment timestamptz := clock_timestamp();
  owner_key text;
  staff_id uuid;
  staff public.qpark_staff%rowtype;
  target_loc_id text;
  op_key text;
  replay jsonb;
  sid text;
  sess public.qpark_parking_sessions%rowtype;
  norm_plate text;
  blk public.qpark_blocked_plates%rowtype;
  reg_owner text;
  loc_name text;
  dur_secs numeric;
  bill_hrs integer;
  due_amt integer;
  inv_id text;
  bill_id text;
  result jsonb;
begin
  -- 1. Per-location Admin Analytics & ML Forecast
  if p_path = '/api/admin/analytics' and p_method = 'GET' then
    staff_id := public.qpark_staff_for_token(p_token, moment, true);
    select * into staff from public.qpark_staff where id = staff_id;
    target_loc_id := case
      when staff.role = 'SUPERADMIN' then coalesce(nullif(p_query->>'location_id', ''), staff.location_id, 'LOC-DEFAULT')
      else coalesce(staff.location_id, 'LOC-DEFAULT')
    end;
    return public.qpark_analytics_for_location(p_query, moment, target_loc_id)
      || jsonb_build_object('server_time', public.qpark_epoch(moment));
  end if;

  -- 2. Officer Flag Unpaid Free-Flow Exit (frees slot +1 and blocks plate across all QPark entries)
  if p_path = '/api/officer/flag-unpaid-exit' and p_method = 'POST' then
    staff_id := public.qpark_staff_for_token(p_token, moment, false);
    select * into staff from public.qpark_staff where id = staff_id;
    perform public.qpark_maintain(moment);
    op_key := p_body->>'operation_key';
    replay := public.qpark_operation_replay(op_key, 'flag_unpaid_exit', staff_id::text, p_body);
    if replay is null then
      sid := p_body->>'session_id';
      select * into sess from public.qpark_parking_sessions where id = sid for update;
      if not found then
        perform public.qpark_fail('Sesi parkir tidak ditemukan.', 'not_found', 404);
      end if;
      if staff.role <> 'SUPERADMIN' and coalesce(staff.location_id, 'LOC-DEFAULT') <> sess.location_id then
        perform public.qpark_fail('Kendaraan ini terdaftar di lokasi parkir lain.', 'location_mismatch', 403);
      end if;
      select name into loc_name from public.qpark_locations where id = sess.location_id;
      dur_secs := greatest(0, extract(epoch from (moment - sess.entered_at)));
      bill_hrs := greatest(1, floor(dur_secs / 3600.0)::integer);
      due_amt := bill_hrs * sess.hourly_rate;

      if sess.state <> 'COMPLETED' then
        update public.qpark_authorizations set state = 'CANCELLED' where session_id = sess.id and state = 'ACTIVE';
        update public.qpark_parking_sessions set state = 'COMPLETED', exited_at = moment, exited_by = staff_id where id = sess.id;
      end if;

      insert into public.qpark_blocked_plates(plate, session_id, location_id, location_name, amount, reason, created_at, cleared_at)
      values (sess.plate, sess.id, sess.location_id, coalesce(loc_name, sess.location_id), due_amt,
        'Keluar tanpa melunasi tagihan parkir (Free-Flow).', moment, null)
      on conflict (plate) do update set
        session_id = excluded.session_id,
        location_id = excluded.location_id,
        location_name = excluded.location_name,
        amount = public.qpark_blocked_plates.amount + excluded.amount,
        reason = excluded.reason,
        created_at = excluded.created_at,
        cleared_at = null;

      -- If registered to a Google user, also record an immediately overdue postpaid bill so they can settle via Dompet/Top Up
      select owner into reg_owner from public.qpark_vehicle_categories where plate = sess.plate limit 1;
      if reg_owner is not null then
        inv_id := public.qpark_id('INV');
        insert into public.qpark_invoices(id, session_id, kind, amount, hours, duration_seconds, issued_at, expires_at, state, window_id, paid_at, payment_method, paid_by)
        values (inv_id, sess.id, 'BASE', due_amt, bill_hrs, dur_secs, moment, moment, 'PAID', null, moment, 'BAYAR_NANTI', staff_id::text);
        bill_id := public.qpark_id('PBD');
        insert into public.qpark_postpaid_bills(id, owner, session_id, invoice_id, location_id, location_name, plate, amount, status, created_at, due_at)
        values (bill_id, reg_owner, sess.id, inv_id, sess.location_id, coalesce(loc_name, sess.location_id), sess.plate, due_amt, 'UNPAID', moment, moment);
      end if;

      perform public.qpark_audit_event('UNPAID_EXIT_FLAGGED', sess.id, staff_id::text, moment, sess.plate || ':' || due_amt::text);
      replay := jsonb_build_object('session_id', sess.id, 'flagged', true, 'blocked_plate', sess.plate, 'amount', due_amt);
      perform public.qpark_operation_save(op_key, 'flag_unpaid_exit', staff_id::text, p_body, replay, moment);
    end if;

    return replay || jsonb_build_object(
      'session', public.qpark_session_view(replay->>'session_id', moment, false),
      'server_time', public.qpark_epoch(moment)
    );
  end if;

  -- 3. Surface plate-level blacklist on officer plate lookup
  if p_path = '/api/officer/vehicle-type' and p_method = 'GET' then
    result := public.qpark_request_v10(p_method, p_path, p_query, p_body, p_token);
    norm_plate := public.qpark_plate(p_query->>'plate');
    select * into blk from public.qpark_blocked_plates where plate = norm_plate and cleared_at is null;
    if found then
      return result || jsonb_build_object(
        'blocked', true,
        'overdue_postpaid_amount', greatest(coalesce((result->>'overdue_postpaid_amount')::integer, 0), blk.amount),
        'blocked_reason', blk.reason
      );
    end if;
    return result;
  end if;

  -- 4. Block blacklisted plates on officer entry (even if unregistered or new Google account)
  if p_path = '/api/officer/entry' and p_method = 'POST' then
    norm_plate := public.qpark_plate(p_body->>'plate');
    select * into blk from public.qpark_blocked_plates where plate = norm_plate and cleared_at is null;
    if found then
      perform public.qpark_fail(
        'Akses masuk diblokir: nopol ' || norm_plate || ' tercatat keluar tanpa melunasi tagihan (Rp' || blk.amount::text || '). Lunasi tagihan di aplikasi/kasir untuk membuka blokir.',
        'plate_blocked',
        409
      );
    end if;
    return public.qpark_request_v10(p_method, p_path, p_query, p_body, p_token);
  end if;

  -- 5. Automatically clear plate blacklist when owner settles all unpaid bills (via settle or top-up auto-debit)
  if p_method = 'POST' and p_path in ('/api/wallet/topup', '/api/customer/postpaid/settle') then
    result := public.qpark_request_v10(p_method, p_path, p_query, p_body, p_token);
    if auth.uid() is not null then
      owner_key := 'user:' || auth.uid()::text;
    elsif p_query->>'_customer_key' ~ '^[a-f0-9]{48}$' then
      owner_key := 'demo:' || encode(extensions.digest(p_query->>'_customer_key', 'sha256'), 'hex');
    end if;
    if owner_key is not null and coalesce((result->>'postpaid_unpaid_count')::integer, 1) = 0 then
      update public.qpark_blocked_plates
      set cleared_at = moment
      where cleared_at is null
        and plate in (select plate from public.qpark_vehicle_categories where owner = owner_key);
    end if;
    return result;
  end if;

  return public.qpark_request_v10(p_method, p_path, p_query, p_body, p_token);
end;
$$;

revoke all on function public.qpark_request(text, text, jsonb, jsonb, text) from public;
grant execute on function public.qpark_request(text, text, jsonb, jsonb, text) to anon, authenticated;

commit;
