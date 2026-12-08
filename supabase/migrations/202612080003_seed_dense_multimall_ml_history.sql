begin;

-- Dense 21-day multi-mall realistic parking dataset + lively active vehicles per mall
-- Designed for QPark ML Telemetry Studio (3D Isometric Topography, OLS Scatter, Logistic Confusion Matrix).
-- Safe & idempotent: only manages ID prefixes `QP-HIST-`, `INV-HIST-`, and `QP-LIVE-` (never touches real user sessions).

-- Ensure qpark_settings history window covers at least the last 22 days without losing current capacity/rates.
update public.qpark_settings
set started_at = least(started_at, clock_timestamp() - interval '22 days'),
    updated_at = least(updated_at, clock_timestamp() - interval '22 days')
where singleton;

-- Clean previous seed rows if re-run
delete from public.qpark_invoices where id like 'INV-HIST-%';
delete from public.qpark_parking_sessions where id like 'QP-HIST-%' or id like 'QP-LIVE-%';

do $$
declare
  now_wib timestamp := (clock_timestamp() at time zone 'Asia/Jakarta');
  base_day date := (now_wib::date - 21);
  cap integer;
  staff_uuid uuid;
  loc_rec record;
  valid_locs text[];
  -- Authentic Indonesian regional prefixes (DIY, Jakarta, Solo, Semarang, Kedu, Bandung, Surabaya, Bali, Bogor, Malang, Sidoarjo)
  prefixes text[] := array[
    'AB','AB','AB','AB','AB','B','B','B','AD','AD','H','H','AA','D','L','DK','F','N','W','AG','G','K','R'
  ];
  suffixes text[] := array[
    'KQ','YM','PQR','GZ','LP','FA','NB','VZ','EX','RT','BH','DS','MK','WN','TY','JR',
    'SL','CP','HK','ZN','AF','BD','CG','DE','FH','GJ','KL','MN','PR','ST','VW','XY',
    'AA','BB','CC','DD','EF','GH','JK','LM','NP','QR','SU','WX','ZA','KB','MC','ND'
  ];
  methods text[] := array['EWALLET','EWALLET','EWALLET','KASIR','QR_SIMULASI','MANUAL'];
  d integer;
  w integer;
  i integer;
  seq_no integer := 0;
  live_no integer := 0;
  -- 8 rich daily arrival waves across 24h for sculpted 3D Isometric Topography (peaks at lunch 12-14 & evening 17-20)
  wave_hours numeric[]   := array[ 1.0,  6.5,  9.0, 11.5, 14.0, 17.5, 19.5, 22.0];
  wave_ratios numeric[]  := array[0.08, 0.24, 0.50, 0.90, 0.58, 0.94, 0.72, 0.22];
  wave_durs integer[]    := array[  75,   95,  120,  155,  115,  160,  125,   80];
  target_cnt integer;
  day_factor numeric;
  dow integer;
  enter_wib timestamp;
  exit_wib timestamp;
  enter_ts timestamptz;
  exit_ts timestamptz;
  dur_min integer;
  v_type text;
  h_rate integer;
  loc_id text;
  p_prefix text;
  p_num integer;
  p_suffix text;
  plate_str text;
  sid text;
  inv_id text;
  bill_hrs integer;
  pay_method text;
  live_cars integer;
  live_motors integer;
begin
  select capacity into cap from public.qpark_settings where singleton;
  cap := coalesce(cap, 40);

  select id into staff_uuid from public.qpark_staff where active order by created_at asc limit 1;
  select array_agg(id order by id) into valid_locs from public.qpark_locations where active;
  if valid_locs is null or array_length(valid_locs, 1) = 0 then
    valid_locs := array['LOC-DEFAULT'];
  end if;

  -- 1. Seed 21 days of dense realistic completed parking sessions across all active malls
  for d in 0..20 loop
    dow := extract(isodow from (base_day + d))::integer; -- 1=Mon .. 7=Sun
    -- Distinct weekday vs Friday vs Weekend curve so 3D surface & day-of-week ML features shine
    day_factor := case
      when dow = 6 then 1.08   -- Saturday peak
      when dow = 7 then 1.04   -- Sunday busy
      when dow = 5 then 1.02   -- Friday evening surge
      when dow = 1 then 0.86   -- Monday calmer
      when dow = 2 then 0.90   -- Tuesday moderate
      when dow = 3 then 0.95   -- Wednesday rising
      else 0.98                -- Thursday brisk
    end;

    for w in 1..array_length(wave_hours, 1) loop
      target_cnt := greatest(2, least(cap - 1, round(cap * wave_ratios[w] * day_factor)::integer));
      for i in 1..target_cnt loop
        seq_no := seq_no + 1;

        enter_wib := (base_day + d)::timestamp
          + make_interval(mins => round(wave_hours[w] * 60)::integer + ((seq_no * 17 + i * 7) % 50) - 25);
        dur_min := greatest(45, wave_durs[w] + ((seq_no * 13 + i * 11) % 44) - 22);
        exit_wib := enter_wib + make_interval(mins => dur_min);

        enter_ts := enter_wib at time zone 'Asia/Jakarta';
        exit_ts := exit_wib at time zone 'Asia/Jakarta';

        continue when exit_ts >= (clock_timestamp() - interval '10 minutes');

        p_prefix := prefixes[1 + ((seq_no * 7 + d * 3) % array_length(prefixes, 1))];
        p_num := 1011 + ((seq_no * 137 + d * 53 + i * 19) % 7900);
        p_suffix := suffixes[1 + ((seq_no * 11 + i * 5) % array_length(suffixes, 1))];
        plate_str := p_prefix || p_num::text || p_suffix;

        v_type := case when (seq_no % 5) in (0, 1) then 'MOTOR' else 'MOBIL' end;
        loc_id := valid_locs[1 + ((seq_no + d + w) % array_length(valid_locs, 1))];
        h_rate := case when v_type = 'MOTOR' then 2000 else 5000 end;
        bill_hrs := greatest(1, floor(dur_min / 60.0)::integer);
        pay_method := methods[1 + (seq_no % array_length(methods, 1))];

        sid := 'QP-HIST-' || lpad(seq_no::text, 6, '0');
        inv_id := 'INV-HIST-' || lpad(seq_no::text, 6, '0');

        insert into public.qpark_parking_sessions(
          id, plate, vehicle_type, hourly_rate, entered_at, entered_by, state, exited_at, exited_by, location_id
        ) values (
          sid, plate_str, v_type, h_rate, enter_ts, staff_uuid, 'COMPLETED', exit_ts, staff_uuid, loc_id
        );

        insert into public.qpark_invoices(
          id, session_id, kind, amount, hours, duration_seconds, issued_at, expires_at, state, window_id, paid_at, payment_method, paid_by
        ) values (
          inv_id, sid, 'BASE', bill_hrs * h_rate, bill_hrs, dur_min * 60,
          exit_ts - interval '5 minutes', exit_ts, 'PAID', null,
          exit_ts - interval '4 minutes', pay_method, 'SYSTEM'
        );
      end loop;
    end loop;
  end loop;

  -- 2. Seed lively realistic currently-parked vehicles (`IN_AREA`) in EVERY active mall
  -- Carefully bounded per-location (<40% capacity) so every mall looks busy yet has plenty of open slots for live demo!
  for loc_rec in
    select id, car_capacity, motor_capacity, car_rate, motor_rate
    from public.qpark_locations
    where active
    order by id
  loop
    live_cars := greatest(1, least(3, floor(loc_rec.car_capacity * 0.25)::integer));
    live_motors := greatest(1, least(3, floor(loc_rec.motor_capacity * 0.20)::integer));

    for i in 1..live_cars loop
      live_no := live_no + 1;
      p_prefix := prefixes[1 + ((live_no * 5) % array_length(prefixes, 1))];
      p_num := 2100 + ((live_no * 193) % 6800);
      p_suffix := suffixes[1 + ((live_no * 9) % array_length(suffixes, 1))];
      plate_str := p_prefix || p_num::text || p_suffix;
      sid := 'QP-LIVE-' || lpad(live_no::text, 4, '0');
      insert into public.qpark_parking_sessions(
        id, plate, vehicle_type, hourly_rate, entered_at, entered_by, state, exited_at, exited_by, location_id
      ) values (
        sid, plate_str, 'MOBIL', coalesce(loc_rec.car_rate, 5000),
        clock_timestamp() - make_interval(mins => 18 + (live_no * 11) % 95),
        staff_uuid, 'IN_AREA', null, null, loc_rec.id
      );
    end loop;

    for i in 1..live_motors loop
      live_no := live_no + 1;
      p_prefix := prefixes[1 + ((live_no * 3 + 1) % array_length(prefixes, 1))];
      p_num := 3200 + ((live_no * 167) % 5800);
      p_suffix := suffixes[1 + ((live_no * 7 + 2) % array_length(suffixes, 1))];
      plate_str := p_prefix || p_num::text || p_suffix;
      sid := 'QP-LIVE-' || lpad(live_no::text, 4, '0');
      insert into public.qpark_parking_sessions(
        id, plate, vehicle_type, hourly_rate, entered_at, entered_by, state, exited_at, exited_by, location_id
      ) values (
        sid, plate_str, 'MOTOR', coalesce(loc_rec.motor_rate, 2000),
        clock_timestamp() - make_interval(mins => 12 + (live_no * 9) % 80),
        staff_uuid, 'IN_AREA', null, null, loc_rec.id
      );
    end loop;
  end loop;
end $$;

commit;
