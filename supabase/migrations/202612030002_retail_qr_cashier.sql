begin;

-- Retail / Minimarket self check-in via Location QR (`QPARK-LOC:<id>`) + Cashier checkout settlement (`QPK.<session_id>`).

-- Allow self check-in sessions without a gate staff member.
alter table public.qpark_parking_sessions alter column entered_by drop not null;

-- Allow Rp0 invoices for cashier shopping validation ("Gratis Parkir") and KASIR/GRATIS_KASIR payment methods.
alter table public.qpark_invoices drop constraint if exists qpark_invoices_amount_check;
alter table public.qpark_invoices add constraint qpark_invoices_amount_check check (amount >= 0);

alter table public.qpark_invoices drop constraint if exists qpark_invoices_payment_method_check;
alter table public.qpark_invoices add constraint qpark_invoices_payment_method_check
  check (payment_method in ('QR_SIMULASI', 'MANUAL', 'EWALLET', 'KASIR', 'GRATIS_KASIR'));

-- Idempotently wrap qpark_request -> qpark_request_v6 so this script can be re-run safely.
do $$
begin
  if not exists (
    select 1 from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname = 'qpark_request_v6'
  ) then
    alter function public.qpark_request(text, text, jsonb, jsonb, text) rename to qpark_request_v6;
    revoke all on function public.qpark_request_v6(text, text, jsonb, jsonb, text) from public, anon, authenticated;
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
<<v7_api>>
declare
  moment timestamptz := clock_timestamp();
  owner_key text;
  staff_id uuid;
  staff public.qpark_staff%rowtype;
  loc public.qpark_locations%rowtype;
  sess public.qpark_parking_sessions%rowtype;
  inv public.qpark_invoices%rowtype;
  promo_row public.qpark_promos%rowtype;
  has_pending boolean := false;
  raw_qr text;
  target_loc_id text;
  norm_plate text;
  v_kind text;
  reg_kind text;
  cap_used integer;
  cap_limit integer;
  hourly_rate_val integer;
  sid text;
  inv_id text;
  att_id text;
  win_id text;
  win_seq integer;
  op_key text;
  replay jsonb;
  pay_now boolean;
  paid_now boolean := false;
  pay_method text;
  disc integer := 0;
  payable integer := 0;
  bal integer := 0;
  new_bal integer := 0;
  tx_id text;
  dur_secs double precision;
  bill_hours integer;
  bill_amount integer;
  due_amount integer;
  already_paid boolean;
  view_json jsonb;
  settle_mode text;
  is_free boolean;
  charged integer;
  method_label text;
  note_text text;
begin
  if jsonb_typeof(p_body) is distinct from 'object' or jsonb_typeof(p_query) is distinct from 'object' then
    perform public.qpark_fail('Payload JSON harus objek.', 'payload', 400);
  end if;

  if auth.uid() is not null then
    if not exists(select 1 from public.profiles where id = auth.uid() and active) then
      perform public.qpark_fail('Akun tidak aktif.', 'customer_identity', 403);
    end if;
    owner_key := 'user:' || auth.uid()::text;
  elsif p_query->>'_customer_key' ~ '^[a-f0-9]{48}$' then
    owner_key := 'demo:' || encode(extensions.digest(p_query->>'_customer_key', 'sha256'), 'hex');
  end if;

  -- 1. Customer Self Check-in via Location QR (`QPARK-LOC:<id>`) + optional Instant Pay
  if p_path = '/api/customer/checkin' and p_method = 'POST' then
    if owner_key is null then
      perform public.qpark_fail('Identitas pelanggan diperlukan.', 'customer_identity', 401);
    end if;
    perform public.qpark_maintain(moment);
    op_key := p_body->>'operation_key';
    replay := public.qpark_operation_replay(op_key, 'self_checkin', owner_key, p_body);
    if replay is null then
      raw_qr := trim(coalesce(nullif(p_body->>'qr', ''), nullif(p_body->>'location_id', ''), ''));
      if upper(raw_qr) like 'QPARK-LOC:%' then
        target_loc_id := trim(substr(raw_qr, 11));
      else
        target_loc_id := raw_qr;
      end if;
      if target_loc_id = '' then
        perform public.qpark_fail('Kode QR lokasi parkir tidak valid.', 'invalid_qr', 400);
      end if;

      select * into loc from public.qpark_locations where id = target_loc_id for update;
      if not found then
        perform public.qpark_fail('Lokasi parkir tidak ditemukan.', 'location_not_found', 404);
      end if;
      if not loc.active then
        perform public.qpark_fail('Lokasi parkir sedang nonaktif.', 'location_inactive', 409);
      end if;

      norm_plate := public.qpark_plate(p_body->>'plate');
      if exists(select 1 from public.qpark_parking_sessions where plate = norm_plate and state <> 'COMPLETED') then
        perform public.qpark_fail('Kendaraan ini masih memiliki sesi parkir aktif.', 'duplicate_plate', 409);
      end if;

      select vehicle_type into reg_kind
      from public.qpark_vehicle_categories
      where owner = owner_key and plate = norm_plate limit 1;

      if reg_kind is null then
        select vehicle_type into reg_kind
        from public.qpark_vehicle_categories
        where plate = norm_plate limit 1;
      end if;

      v_kind := coalesce(nullif(p_body->>'vehicle_type', ''), reg_kind, 'MOBIL');
      if v_kind not in ('MOBIL', 'MOTOR') then
        perform public.qpark_fail('Pilih kategori Mobil atau Motor.', 'vehicle', 400);
      end if;

      insert into public.qpark_vehicle_categories(owner, plate, vehicle_type, is_ev)
      values (owner_key, norm_plate, v_kind, false)
      on conflict (owner, plate) do nothing;

      select count(*) into cap_used
      from public.qpark_parking_sessions
      where state <> 'COMPLETED' and vehicle_type = v_kind and location_id = loc.id;

      cap_limit := case when v_kind = 'MOTOR' then loc.motor_capacity else loc.car_capacity end;
      if cap_used >= cap_limit then
        perform public.qpark_fail('Slot parkir di ' || loc.name || ' sedang penuh.', 'full', 409);
      end if;

      hourly_rate_val := case when v_kind = 'MOTOR' then loc.motor_rate else loc.car_rate end;
      sid := public.qpark_id('QP');
      insert into public.qpark_parking_sessions(id, plate, vehicle_type, hourly_rate, entered_at, entered_by, state, location_id)
      values (sid, norm_plate, v_kind, hourly_rate_val, moment, null, 'IN_AREA', loc.id);

      insert into public.qpark_customer_links(session_id, owner)
      values (sid, owner_key)
      on conflict (session_id) do nothing;

      perform public.qpark_audit_event('SELF_CHECKIN', sid, owner_key, moment, loc.id);

      pay_now := coalesce((p_body->>'pay_now')::boolean, false);
      if pay_now then
        pay_method := coalesce(nullif(p_body->>'pay_method', ''), 'EWALLET');
        if pay_method not in ('EWALLET', 'QR_SIMULASI') then
          perform public.qpark_fail('Metode bayar instan tidak valid.', 'payment_method', 400);
        end if;

        if nullif(p_body->>'promo_id', '') is not null then
          select * into promo_row from public.qpark_promos where id = p_body->>'promo_id';
          if not found then perform public.qpark_fail('Promo tidak ditemukan.', 'promo_not_found', 404); end if;
          if promo_row.location_id <> loc.id then perform public.qpark_fail('Promo tidak berlaku untuk lokasi parkir ini.', 'promo_location', 400); end if;
          if not promo_row.active or moment < promo_row.starts_at or moment > promo_row.ends_at then
            perform public.qpark_fail('Promo sudah berakhir atau belum berlaku.', 'promo_expired', 409);
          end if;
          disc := case when promo_row.discount_type = 'PERCENT' then (hourly_rate_val * promo_row.discount_value) / 100 else promo_row.discount_value end;
          disc := greatest(0, least(hourly_rate_val, disc));
        end if;

        payable := greatest(0, hourly_rate_val - disc);
        inv_id := public.qpark_id('INV');
        insert into public.qpark_invoices(id, session_id, kind, amount, hours, duration_seconds, issued_at, expires_at, state, window_id, paid_at)
        values (inv_id, sid, 'BASE', payable, 1, 0, moment, moment + interval '5 minutes', 'PENDING', null, null);

        if pay_method = 'EWALLET' then
          insert into public.qpark_wallets(owner, balance, updated_at) values (owner_key, 0, moment) on conflict (owner) do nothing;
          select balance into bal from public.qpark_wallets where owner = owner_key for update;
          if bal < payable then
            perform public.qpark_fail('Saldo Dompet QPark tidak mencukupi. Silakan Top Up atau pilih Bayar di Kasir.', 'insufficient_balance', 409);
          end if;
          new_bal := bal - payable;
          update public.qpark_wallets set balance = new_bal, updated_at = moment where owner = owner_key;
          if payable > 0 then
            tx_id := public.qpark_id('WLT');
            insert into public.qpark_wallet_transactions(id, owner, kind, amount, balance_after, description, reference_id, created_at)
            values (tx_id, owner_key, 'PAYMENT', payable, new_bal,
              'Check-in & bayar parkir ' || norm_plate || ' · ' || loc.name, inv_id, moment);
          end if;
        end if;

        att_id := public.qpark_id('PAY');
        insert into public.qpark_payment_attempts(id, invoice_id, operation_key, outcome, server_time)
        values (att_id, inv_id, op_key, 'SUCCESS', moment);

        win_id := public.qpark_id('WIN');
        insert into public.qpark_exit_windows(id, session_id, invoice_id, sequence, paid_at, deadline, token_hash)
        values (win_id, sid, inv_id, 1, moment, moment + interval '15 minutes',
          encode(extensions.digest(public.qpark_qr(win_id), 'sha256'), 'hex'));

        update public.qpark_invoices
        set state = 'PAID', paid_at = moment, payment_method = pay_method, paid_by = owner_key
        where id = inv_id;

        perform public.qpark_audit_event('PAYMENT_SUCCESS', inv_id, owner_key, moment, pay_method);
        paid_now := true;
      end if;

      replay := jsonb_build_object(
        'session_id', sid,
        'invoice_id', inv_id,
        'paid_now', paid_now,
        'payable', payable,
        'discount', disc
      );
      perform public.qpark_operation_save(op_key, 'self_checkin', owner_key, p_body, replay, moment);
    end if;

    select coalesce(balance, 0) into bal from public.qpark_wallets where owner = owner_key;
    return replay || jsonb_build_object(
      'session', public.qpark_session_view(replay->>'session_id', moment, true),
      'balance', coalesce(bal, 0),
      'server_time', public.qpark_epoch(moment)
    );
  end if;

  -- 2. Cashier / Staff Inspect Customer Ticket QR (`QPK.<session_id>`, `QPP.<inv_id>`, session_id, or plate)
  if p_path = '/api/officer/cashier-inspect' and p_method = 'POST' then
    staff_id := public.qpark_staff_for_token(p_token, moment, false);
    select * into staff from public.qpark_staff where id = staff_id;
    perform public.qpark_maintain(moment);

    raw_qr := trim(coalesce(nullif(p_body->>'qr', ''), nullif(p_body->>'session_id', ''), nullif(p_body->>'plate', ''), ''));
    if raw_qr = '' then
      perform public.qpark_fail('Masukkan atau pindai QR tiket parkir pelanggan.', 'invalid_qr', 400);
    end if;

    if raw_qr like 'QPK.%' then
      select * into sess from public.qpark_parking_sessions where id = trim(substr(raw_qr, 5));
    elsif raw_qr like 'QPP.SIMULASI.%' then
      select s.* into sess from public.qpark_invoices i join public.qpark_parking_sessions s on s.id = i.session_id where i.id = trim(substr(raw_qr, 14));
    elsif raw_qr like 'QPP.%' then
      select s.* into sess from public.qpark_invoices i join public.qpark_parking_sessions s on s.id = i.session_id where i.id = trim(substr(raw_qr, 5));
    else
      select * into sess from public.qpark_parking_sessions where id = raw_qr;
      if not found then
        norm_plate := public.qpark_plate(raw_qr);
        select * into sess from public.qpark_parking_sessions where plate = norm_plate and state <> 'COMPLETED' limit 1;
      end if;
    end if;

    if not found then
      perform public.qpark_fail('Tiket parkir aktif tidak ditemukan.', 'not_found', 404);
    end if;
    if staff.role <> 'SUPERADMIN' and coalesce(staff.location_id, 'LOC-DEFAULT') <> sess.location_id then
      perform public.qpark_fail('Kendaraan ini terdaftar di lokasi parkir lain.', 'location_mismatch', 403);
    end if;
    if sess.state = 'COMPLETED' then
      perform public.qpark_fail('Sesi parkir ini sudah selesai.', 'completed', 409);
    end if;

    view_json := public.qpark_session_view(sess.id, moment, false);
    select * into inv from public.qpark_invoices where session_id = sess.id and state = 'PENDING' limit 1;
    has_pending := found;
    already_paid := (view_json->>'window_status' = 'VALID') and (not has_pending);

    if already_paid then
      due_amount := 0;
    elsif has_pending then
      due_amount := inv.amount;
    else
      dur_secs := greatest(0, extract(epoch from (moment - sess.entered_at)));
      bill_hours := greatest(1, floor(dur_secs / 3600.0)::integer);
      due_amount := bill_hours * sess.hourly_rate;
    end if;

    return jsonb_build_object(
      'session', view_json,
      'due_amount', due_amount,
      'already_paid', already_paid,
      'server_time', public.qpark_epoch(moment)
    );
  end if;

  -- 3. Cashier / Staff Settle Customer Ticket (`CASHIER_PAID` or `CASHIER_FREE`)
  if p_path = '/api/officer/cashier-settle' and p_method = 'POST' then
    staff_id := public.qpark_staff_for_token(p_token, moment, false);
    select * into staff from public.qpark_staff where id = staff_id;
    perform public.qpark_maintain(moment);

    op_key := p_body->>'operation_key';
    replay := public.qpark_operation_replay(op_key, 'cashier_settle', staff_id::text, p_body);
    if replay is null then
      sid := p_body->>'session_id';
      settle_mode := coalesce(nullif(p_body->>'mode', ''), 'CASHIER_PAID');
      if settle_mode not in ('CASHIER_PAID', 'CASHIER_FREE') then
        perform public.qpark_fail('Pilih mode Bayar di Kasir atau Gratis Parkir.', 'mode', 400);
      end if;

      select * into sess from public.qpark_parking_sessions where id = sid for update;
      if not found then
        perform public.qpark_fail('Sesi parkir tidak ditemukan.', 'not_found', 404);
      end if;
      if staff.role <> 'SUPERADMIN' and coalesce(staff.location_id, 'LOC-DEFAULT') <> sess.location_id then
        perform public.qpark_fail('Kendaraan ini terdaftar di lokasi parkir lain.', 'location_mismatch', 403);
      end if;
      if sess.state = 'COMPLETED' then
        perform public.qpark_fail('Sesi parkir sudah selesai.', 'completed', 409);
      end if;
      if sess.state <> 'IN_AREA' then
        perform public.qpark_fail('Sesi tidak dapat diproses kasir saat ini.', 'state', 409);
      end if;

      view_json := public.qpark_session_view(sess.id, moment, false);
      select * into inv from public.qpark_invoices where session_id = sess.id and state = 'PENDING' limit 1;
      has_pending := found;

      if (view_json->>'window_status' = 'VALID') and (not has_pending) then
        replay := jsonb_build_object('session_id', sess.id, 'mode', settle_mode, 'amount_charged', 0, 'settled', true);
      else
        dur_secs := greatest(0, extract(epoch from (moment - sess.entered_at)));
        bill_hours := greatest(1, floor(dur_secs / 3600.0)::integer);
        bill_amount := bill_hours * sess.hourly_rate;
        is_free := (settle_mode = 'CASHIER_FREE');
        charged := case when is_free then 0 when has_pending then inv.amount else bill_amount end;
        method_label := case when is_free then 'GRATIS_KASIR' else 'KASIR' end;

        if has_pending then
          inv_id := inv.id;
          if is_free then
            update public.qpark_invoices set amount = 0 where id = inv_id;
          end if;
        else
          inv_id := public.qpark_id('INV');
          insert into public.qpark_invoices(id, session_id, kind, amount, hours, duration_seconds, issued_at, expires_at, state, window_id, paid_at)
          values (inv_id, sess.id, 'BASE', charged, bill_hours, dur_secs, moment, moment + interval '5 minutes', 'PENDING', null, null);
        end if;

        att_id := public.qpark_id('PAY');
        insert into public.qpark_payment_attempts(id, invoice_id, operation_key, outcome, server_time)
        values (att_id, inv_id, op_key, 'SUCCESS', moment);

        select coalesce(max(sequence), 0) + 1 into win_seq from public.qpark_exit_windows where session_id = sess.id;
        win_id := public.qpark_id('WIN');
        insert into public.qpark_exit_windows(id, session_id, invoice_id, sequence, paid_at, deadline, token_hash)
        values (win_id, sess.id, inv_id, win_seq, moment, moment + interval '15 minutes',
          encode(extensions.digest(public.qpark_qr(win_id), 'sha256'), 'hex'));

        update public.qpark_invoices
        set state = 'PAID', paid_at = moment, payment_method = method_label, received = charged, change_amount = 0, paid_by = staff_id::text
        where id = inv_id;

        note_text := left(trim(coalesce(p_body->>'note', '')), 120);
        perform public.qpark_audit_event('CASHIER_SETTLED', sess.id, staff_id::text, moment,
          case when note_text <> '' then method_label || ':' || note_text else method_label end);

        replay := jsonb_build_object(
          'session_id', sess.id,
          'invoice_id', inv_id,
          'mode', settle_mode,
          'amount_charged', charged,
          'settled', true
        );
      end if;
      perform public.qpark_operation_save(op_key, 'cashier_settle', staff_id::text, p_body, replay, moment);
    end if;

    return replay || jsonb_build_object(
      'session', public.qpark_session_view(replay->>'session_id', moment, false),
      'server_time', public.qpark_epoch(moment)
    );
  end if;

  return public.qpark_request_v6(p_method, p_path, p_query, p_body, p_token);
end;
$$;

revoke all on function public.qpark_request(text, text, jsonb, jsonb, text) from public;
grant execute on function public.qpark_request(text, text, jsonb, jsonb, text) to anon, authenticated;

commit;
