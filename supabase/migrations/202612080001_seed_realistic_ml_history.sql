begin;

-- Realistic 14-day historical parking dataset (authentic Indonesian plate patterns)
-- so OLS Linear Regression (count forecast) and Logistic Regression (>=80% full probability)
-- have genuine daily rush-hour patterns (quiet morning, lunch peak, evening peak) to learn from.
-- Safe & idempotent: only manages rows with ID prefix `QP-HIST-` / `INV-HIST-`, never touches live sessions.

-- Ensure qpark_settings window covers at least the last 15 days without losing current capacity/rates.
update public.qpark_settings
set started_at = least(started_at, clock_timestamp() - interval '15 days'),
    updated_at = least(updated_at, clock_timestamp() - interval '15 days')
where singleton;

-- Clean previous historical seed if re-run
delete from public.qpark_invoices where id like 'INV-HIST-%';
delete from public.qpark_parking_sessions where id like 'QP-HIST-%';

do $$
declare
  now_wib timestamp := (clock_timestamp() at time zone 'Asia/Jakarta');
  base_day date := (now_wib::date - 14);
  cap integer;
  staff_uuid uuid;
  loc_ids text[] := array['LOC-DEFAULT', 'LOC-2', 'LOC-3', 'LOC-4', 'LOC-5', 'LOC-6'];
  valid_locs text[];
  -- Authentic Indonesian regional prefixes (DIY, Jakarta, Solo, Semarang, Kedu, Bandung, Surabaya, Bali, Bogor, Malang, Sidoarjo)
  prefixes text[] := array[
    'AB','AB','AB','AB','B','B','B','AD','AD','H','H','AA','D','L','DK','F','N','W','AG','G','K','R'
  ];
  suffixes text[] := array[
    'KQ','YM','PQR','GZ','LP','FA','NB','VZ','EX','RT','BH','DS','MK','WN','TY','JR',
    'SL','CP','HK','ZN','AF','BD','CG','DE','FH','GJ','KL','MN','PR','ST','VW','XY',
    'AA','BB','CC','DD','EF','GH','JK','LM','NP','QR','SU','WX','ZA','KB','MC','ND'
  ];
  methods text[] := array['EWALLET','EWALLET','QR_SIMULASI','KASIR','MANUAL'];
  d integer;
  w integer;
  i integer;
  seq_no integer := 0;
  -- 6 realistic daily arrival waves (WIB hour, count % of capacity, avg duration minutes)
  -- Produces clear daily troughs (night/early morning) and >=85% peaks (lunch 12-14 & evening 18-20)
  wave_hours numeric[]   := array[ 7.5,  9.5, 11.5, 14.5, 17.5, 20.5];
  wave_ratios numeric[]  := array[0.22, 0.42, 0.90, 0.45, 0.92, 0.25];
  wave_durs integer[]    := array[  95,  110,  150,  105,  155,   85];
  target_cnt integer;
  day_factor numeric;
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
begin
  select capacity into cap from public.qpark_settings where singleton;
  cap := coalesce(cap, 40);

  select id into staff_uuid from public.qpark_staff where active order by created_at asc limit 1;
  select array_agg(id) into valid_locs from public.qpark_locations where id = any(loc_ids);
  if valid_locs is null or array_length(valid_locs, 1) = 0 then
    valid_locs := array['LOC-DEFAULT'];
  end if;

  for d in 0..13 loop
    -- Slight weekend boost (Sat/Sun slightly busier) + deterministic natural variation
    day_factor := case
      when extract(isodow from (base_day + d)) in (6, 7) then 1.06
      when extract(isodow from (base_day + d)) = 5 then 1.02
      else 0.98
    end;

    for w in 1..array_length(wave_hours, 1) loop
      target_cnt := greatest(2, least(cap - 1, round(cap * wave_ratios[w] * day_factor)::integer));
      for i in 1..target_cnt loop
        seq_no := seq_no + 1;

        -- Spread entry within +/- 25 minutes around wave start (deterministic pseudo-jitter)
        enter_wib := (base_day + d)::timestamp
          + make_interval(mins => round(wave_hours[w] * 60)::integer + ((seq_no * 17 + i * 7) % 50) - 25);
        dur_min := greatest(45, wave_durs[w] + ((seq_no * 13 + i * 11) % 40) - 20);
        exit_wib := enter_wib + make_interval(mins => dur_min);

        enter_ts := enter_wib at time zone 'Asia/Jakarta';
        exit_ts := exit_wib at time zone 'Asia/Jakarta';

        -- Never insert future exits
        continue when exit_ts >= (clock_timestamp() - interval '10 minutes');

        -- Realistic Indonesian license plate (e.g. AB1482KQ, B2719PQR, AD4105YM)
        p_prefix := prefixes[1 + ((seq_no * 7 + d * 3) % array_length(prefixes, 1))];
        p_num := 1011 + ((seq_no * 137 + d * 53 + i * 19) % 7900);
        p_suffix := suffixes[1 + ((seq_no * 11 + i * 5) % array_length(suffixes, 1))];
        plate_str := p_prefix || p_num::text || p_suffix;

        v_type := case when (seq_no % 5) in (0, 1) then 'MOTOR' else 'MOBIL' end;
        loc_id := valid_locs[1 + ((seq_no + d) % array_length(valid_locs, 1))];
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
end $$;

commit;
