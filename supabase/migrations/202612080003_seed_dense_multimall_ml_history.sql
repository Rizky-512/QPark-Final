begin;

-- Dense 12-day PER-LOCATION realistic parking dataset + lively active vehicles in EVERY mall.
-- Each active location gets its own distinct capacity-calibrated rush-hour curve (Mall vs Station vs Culinary vs Hospital)
-- so per-location OLS Linear Regression, Logistic Regression (>=80%), and 3D Isometric Topography shine on every mall!
-- Safe & idempotent: only manages ID prefixes `QP-HIST-`, `INV-HIST-`, and `QP-LIVE-` (never touches real user sessions).

update public.qpark_settings
set started_at = least(started_at, clock_timestamp() - interval '15 days'),
    updated_at = least(updated_at, clock_timestamp() - interval '15 days')
where singleton;

delete from public.qpark_invoices where id like 'INV-HIST-%';
delete from public.qpark_parking_sessions where id like 'QP-HIST-%' or id like 'QP-LIVE-%';

do $$
declare
  now_wib timestamp := (clock_timestamp() at time zone 'Asia/Jakarta');
  base_day date := (now_wib::date - 10);
  staff_uuid uuid;
  loc_rec record;
  real_cap integer;
  -- Authentic Indonesian regional plate prefixes
  prefixes text[] := array[
    'AB','AB','AB','AB','AB','B','B','B','AD','AD','H','H','AA','D','L','DK','F','N','W','AG','G','K','R'
  ];
  suffixes text[] := array[
    'KQ','YM','PQR','GZ','LP','FA','NB','VZ','EX','RT','BH','DS','MK','WN','TY','JR',
    'SL','CP','HK','ZN','AF','BD','CG','DE','FH','GJ','KL','MN','PR','ST','VW','XY',
    'AA','BB','CC','DD','EF','GH','JK','LM','NP','QR','SU','WX','ZA','KB','MC','ND'
  ];
  methods text[] := array['EWALLET','EWALLET','EWALLET','KASIR','QR_SIMULASI','MANUAL'];
  wave_hours numeric[];
  wave_ratios numeric[];
  wave_durs integer[];
  d integer;
  w integer;
  i integer;
  seq_no integer := 0;
  live_no integer := 0;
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
  select id into staff_uuid from public.qpark_staff where active order by created_at asc limit 1;

  for loc_rec in
    select id, name, car_capacity, motor_capacity, car_rate, motor_rate
    from public.qpark_locations
    where active
    order by id
  loop
    real_cap := greatest(10, coalesce(loc_rec.car_capacity, 10) + coalesce(loc_rec.motor_capacity, 10));

    -- Distinct realistic hourly profile per location type
    if loc_rec.id = 'LOC-4' then
      -- Stasiun Hub: commuter peaks morning (07-09) & afternoon (16-18)
      wave_hours  := array[ 6.5,  8.5, 12.0, 16.0, 18.5, 21.0];
      wave_ratios := array[0.88, 0.70, 0.45, 0.90, 0.72, 0.25];
      wave_durs   := array[ 135,  110,   95,  140,  115,   80];
    elsif loc_rec.id = 'LOC-5' then
      -- Kuliner Kaliurang: lunch (12h) & dinner (18-20h) spikes
      wave_hours  := array[ 7.5, 11.5, 14.5, 18.0, 20.0, 22.0];
      wave_ratios := array[0.18, 0.88, 0.40, 0.94, 0.82, 0.28];
      wave_durs   := array[  75,  130,   90,  145,  120,   75];
    elsif loc_rec.id = 'LOC-6' then
      -- RS Sentra Medika: weekday clinic morning rush (08-11h) & visiting hour (16h)
      wave_hours  := array[ 7.5,  9.5, 12.5, 16.0, 19.0, 21.5];
      wave_ratios := array[0.86, 0.92, 0.55, 0.85, 0.42, 0.18];
      wave_durs   := array[ 145,  150,  110,  135,   95,   75];
    else
      -- Mall / Plaza (LOC-DEFAULT, LOC-2, LOC-3): lunch (12h) & evening/weekend shopping peak (17.5h)
      wave_hours  := array[ 7.5, 10.0, 12.0, 14.5, 17.5, 20.5];
      wave_ratios := array[0.20, 0.48, 0.90, 0.54, 0.94, 0.30];
      wave_durs   := array[  90,  115,  150,  115,  155,   85];
    end if;

    for d in 0..9 loop
      dow := extract(isodow from (base_day + d))::integer; -- 1=Mon .. 7=Sun
      if loc_rec.id = 'LOC-6' then
        day_factor := case when dow in (6, 7) then 0.72 else 1.04 end; -- Hospital busier Mon-Fri
      else
        day_factor := case
          when dow = 6 then 1.08
          when dow = 7 then 1.04
          when dow = 5 then 1.02
          when dow = 1 then 0.86
          when dow = 2 then 0.90
          else 0.96
        end;
      end if;

      for w in 1..array_length(wave_hours, 1) loop
        target_cnt := greatest(
          2,
          least(
            real_cap - 1,
            round(real_cap * wave_ratios[w] * day_factor)::integer
          )
        );

        for i in 1..target_cnt loop
          seq_no := seq_no + 1;

          enter_wib := (base_day + d)::timestamp
            + make_interval(mins => round(wave_hours[w] * 60)::integer + ((seq_no * 17 + i * 7) % 44) - 22);
          dur_min := greatest(45, wave_durs[w] + ((seq_no * 13 + i * 11) % 36) - 18);
          exit_wib := enter_wib + make_interval(mins => dur_min);

          enter_ts := enter_wib at time zone 'Asia/Jakarta';
          exit_ts := exit_wib at time zone 'Asia/Jakarta';

          continue when exit_ts >= (clock_timestamp() - interval '10 minutes');

          p_prefix := prefixes[1 + ((seq_no * 7 + d * 3) % array_length(prefixes, 1))];
          p_num := 1011 + ((seq_no * 137 + d * 53 + i * 19) % 7900);
          p_suffix := suffixes[1 + ((seq_no * 11 + i * 5) % array_length(suffixes, 1))];
          plate_str := p_prefix || p_num::text || p_suffix;

          v_type := case when (seq_no % 5) in (0, 1) then 'MOTOR' else 'MOBIL' end;
          h_rate := case
            when v_type = 'MOTOR' then coalesce(loc_rec.motor_rate, 2000)
            else coalesce(loc_rec.car_rate, 5000)
          end;
          bill_hrs := greatest(1, floor(dur_min / 60.0)::integer);
          pay_method := methods[1 + (seq_no % array_length(methods, 1))];

          sid := 'QP-HIST-' || lpad(seq_no::text, 6, '0');
          inv_id := 'INV-HIST-' || lpad(seq_no::text, 6, '0');

          insert into public.qpark_parking_sessions(
            id, plate, vehicle_type, hourly_rate, entered_at, entered_by, state, exited_at, exited_by, location_id
          ) values (
            sid, plate_str, v_type, h_rate, enter_ts, staff_uuid, 'COMPLETED', exit_ts, staff_uuid, loc_rec.id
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

    -- Seed lively active vehicles (`IN_AREA`) in EVERY mall (<30% of each mall's capacity)
    live_cars := greatest(1, least(4, floor(coalesce(loc_rec.car_capacity, 10) * 0.25)::integer));
    live_motors := greatest(1, least(4, floor(coalesce(loc_rec.motor_capacity, 10) * 0.20)::integer));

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
