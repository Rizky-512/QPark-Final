begin;

-- Factor X Update:
-- 1. 1 Google Account = max 2 Mobil + 2 Motor, globally unique plate + Auto-Tiket on staff entry
-- 2. Bayar Nanti (Postpaid) with Rp25.000 limit & settlement
-- 3. Promo target scope (PARKING / EV / BOTH) including Free Parking & Free EV Charge

-- Allow BAYAR_NANTI on invoices
alter table public.qpark_invoices drop constraint if exists qpark_invoices_payment_method_check;
alter table public.qpark_invoices add constraint qpark_invoices_payment_method_check
  check (payment_method in ('QR_SIMULASI', 'MANUAL', 'EWALLET', 'KASIR', 'GRATIS_KASIR', 'BAYAR_NANTI'));

-- Enforce global uniqueness on customer_vehicles(plate) (keeps earliest claim if any duplicate exists)
delete from public.customer_vehicles a
using public.customer_vehicles b
where a.plate = b.plate and a.ctid > b.ctid;

create unique index if not exists customer_vehicles_plate_global_idx
  on public.customer_vehicles(plate);

-- Postpaid bills table (Bayar Nanti)
create table if not exists public.qpark_postpaid_bills (
  id text primary key,
  owner text not null,
  session_id text not null references public.qpark_parking_sessions(id) on delete cascade,
  invoice_id text not null references public.qpark_invoices(id) on delete cascade,
  location_id text not null,
  location_name text not null default 'QPark',
  plate text not null,
  amount integer not null check (amount > 0),
  status text not null check (status in ('UNPAID', 'PAID')),
  created_at timestamptz not null default now(),
  paid_at timestamptz,
  paid_method text
);
create index if not exists qpark_postpaid_owner_idx
  on public.qpark_postpaid_bills(owner, status, created_at desc);

alter table public.qpark_postpaid_bills enable row level security;
revoke all on public.qpark_postpaid_bills from anon, authenticated;

-- Promo target scope + EV booking promo metadata
alter table public.qpark_promos add column if not exists target text not null default 'PARKING';
alter table public.qpark_promos drop constraint if exists qpark_promos_target_check;
alter table public.qpark_promos add constraint qpark_promos_target_check
  check (target in ('PARKING', 'EV', 'BOTH'));

alter table public.qpark_ev_bookings add column if not exists promo_id text;
alter table public.qpark_ev_bookings add column if not exists promo_title text not null default '';

-- Seed sample Free EV Charge & Free Resto Parking promos
insert into public.qpark_promos(id, location_id, title, description, code, discount_type, discount_value, starts_at, ends_at, active, created_by, target)
select 'PRM-SEED-EV1', 'LOC-DEFAULT', 'Gratis Charge EV 1 Jam · Mall Sentral',
       'Gratis biaya EV Charging untuk pengunjung mall (validasi promo pengelola).',
       'EVGRATIS', 'PERCENT', 100, now() - interval '1 hour', now() + interval '30 days', true, 'SYSTEM', 'EV'
where exists (select 1 from public.qpark_locations where id = 'LOC-DEFAULT')
  and not exists (select 1 from public.qpark_promos where id = 'PRM-SEED-EV1');

insert into public.qpark_promos(id, location_id, title, description, code, discount_type, discount_value, starts_at, ends_at, active, created_by, target)
select 'PRM-SEED-RESTO', 'LOC-5', 'Gratis Parkir Pengunjung Resto',
       'Parkir Rp0 khusus pelanggan kuliner Ruko Kaliurang (validasi kasir atau klaim promo).',
       'RESTOFREE', 'PERCENT', 100, now() - interval '1 hour', now() + interval '30 days', true, 'SYSTEM', 'PARKING'
where exists (select 1 from public.qpark_locations where id = 'LOC-5')
  and not exists (select 1 from public.qpark_promos where id = 'PRM-SEED-RESTO');

-- Idempotently wrap qpark_request -> qpark_request_v7
do $$
begin
  if not exists (
    select 1 from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname = 'qpark_request_v7'
  ) then
    alter function public.qpark_request(text, text, jsonb, jsonb, text) rename to qpark_request_v7;
    revoke all on function public.qpark_request_v7(text, text, jsonb, jsonb, text) from public, anon, authenticated;
  end if;
end $$;

create or replace function public.qpark_postpaid_summary(p_owner text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  bills jsonb;
  unpaid_total integer;
begin
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', b.id, 'session_id', b.session_id, 'invoice_id', b.invoice_id,
    'location_id', b.location_id, 'location_name', b.location_name,
    'plate', b.plate, 'amount', b.amount, 'status', b.status,
    'created_at', public.qpark_epoch(b.created_at),
    'paid_at', public.qpark_epoch(b.paid_at), 'paid_method', b.paid_method
  ) order by (b.status = 'UNPAID') desc, b.created_at desc), '[]'::jsonb),
  coalesce(sum(b.amount) filter (where b.status = 'UNPAID'), 0)::integer
  into bills, unpaid_total
  from public.qpark_postpaid_bills b
  where b.owner = p_owner;

  return jsonb_build_object(
    'postpaid_limit', 25000,
    'postpaid_total', coalesce(unpaid_total, 0),
    'postpaid_bills', bills
  );
end;
$$;
revoke all on function public.qpark_postpaid_summary(text) from public, anon, authenticated;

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
<<v8_api>>
declare
  moment timestamptz := clock_timestamp();
  owner_key text;
  result jsonb;
  norm_plate text;
  replacing_plate text;
  v_kind text;
  quota_used integer;
  reg_owner text;
  sid text;
  sess public.qpark_parking_sessions%rowtype;
  inv public.qpark_invoices%rowtype;
  has_pending boolean := false;
  view_json jsonb;
  op_key text;
  replay jsonb;
  dur_secs double precision;
  bill_hours integer;
  due_amount integer;
  unpaid_now integer;
  inv_id text;
  att_id text;
  win_id text;
  win_seq integer;
  bill_id text;
  loc public.qpark_locations%rowtype;
  method_used text;
  total_settle integer;
  settled_cnt integer;
  bal integer;
  new_bal integer;
  tx_id text;
  promo_row public.qpark_promos%rowtype;
  promo_target text;
  bid text;
  disc integer := 0;
  raw_cost integer;
  final_cost integer;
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

  -- 1. Enforce global unique plate + max 2 MOBIL & 2 MOTOR per account
  if p_path = '/api/customer/vehicle-type' and p_method = 'POST' and coalesce(p_body->>'remove', 'false') <> 'true' then
    if owner_key is null then perform public.qpark_fail('Identitas pelanggan diperlukan.', 'customer_identity', 401); end if;
    norm_plate := public.qpark_plate(p_body->>'plate');
    v_kind := p_body->>'vehicle_type';
    if v_kind not in ('MOBIL', 'MOTOR') then
      perform public.qpark_fail('Pilih Mobil atau Motor.', 'vehicle', 400);
    end if;
    if exists(select 1 from public.qpark_vehicle_categories where plate = norm_plate and owner <> owner_key) then
      perform public.qpark_fail('Nopol ' || norm_plate || ' sudah terdaftar pada akun lain dan tidak dapat didaftarkan ulang.', 'plate_taken', 409);
    end if;
    replacing_plate := case when nullif(trim(coalesce(p_body->>'replacing', '')), '') is not null
      then public.qpark_plate(p_body->>'replacing') else null end;
    select count(*) into quota_used
    from public.qpark_vehicle_categories
    where owner = owner_key and vehicle_type = v_kind and plate <> norm_plate
      and (replacing_plate is null or plate <> replacing_plate);
    if quota_used >= 2 then
      perform public.qpark_fail('Kuota maksimal 2 ' || case when v_kind = 'MOBIL' then 'Mobil' else 'Motor' end || ' per akun sudah tercapai (maks. 2 Mobil & 2 Motor).', 'vehicle_quota', 409);
    end if;
    return public.qpark_request_v7(p_method, p_path, p_query, p_body, p_token);
  end if;

  -- 2. Auto-Tiket: automatically bind session to registered plate owner upon staff entry
  if p_path = '/api/officer/entry' and p_method = 'POST' then
    result := public.qpark_request_v7(p_method, p_path, p_query, p_body, p_token);
    sid := result->'session'->>'id';
    norm_plate := result->'session'->>'plate';
    if sid is not null and norm_plate is not null then
      select owner into reg_owner from public.qpark_vehicle_categories where plate = norm_plate limit 1;
      if reg_owner is not null then
        insert into public.qpark_customer_links(session_id, owner) values (sid, reg_owner) on conflict (session_id) do nothing;
        return result || jsonb_build_object('auto_linked', true);
      end if;
    end if;
    return result;
  end if;

  -- 3. Enrich /api/wallet with Bayar Nanti (postpaid) summary
  if p_path = '/api/wallet' and p_method = 'GET' then
    result := public.qpark_request_v7(p_method, p_path, p_query, p_body, p_token);
    if owner_key is not null then
      return result || public.qpark_postpaid_summary(owner_key);
    end if;
    return result;
  end if;

  -- 4. Bayar Nanti (Postpaid) - exit immediately without congestion, pay later up to Rp25.000
  if p_path = '/api/customer/pay-later' and p_method = 'POST' then
    if owner_key is null then perform public.qpark_fail('Identitas pelanggan diperlukan.', 'customer_identity', 401); end if;
    perform public.qpark_maintain(moment);
    op_key := p_body->>'operation_key';
    replay := public.qpark_operation_replay(op_key, 'pay_later', owner_key, p_body);
    if replay is null then
      sid := p_body->>'session_id';
      if not exists(select 1 from public.qpark_customer_links where session_id = sid and owner = owner_key) then
        perform public.qpark_fail('Tiket tidak tersedia untuk akun ini.', 'ticket_owner', 403);
      end if;
      select * into sess from public.qpark_parking_sessions where id = sid for update;
      if not found then perform public.qpark_fail('Sesi parkir tidak ditemukan.', 'not_found', 404); end if;
      if sess.state <> 'IN_AREA' then perform public.qpark_fail('Sesi tidak dapat menggunakan Bayar Nanti saat ini.', 'state', 409); end if;

      view_json := public.qpark_session_view(sess.id, moment, false);
      select * into inv from public.qpark_invoices where session_id = sess.id and state = 'PENDING' limit 1;
      has_pending := found;

      if (view_json->>'window_status' = 'VALID') and (not has_pending) then
        replay := jsonb_build_object('session_id', sess.id, 'deferred', true, 'amount', 0);
      else
        dur_secs := greatest(0, extract(epoch from (moment - sess.entered_at)));
        bill_hours := greatest(1, floor(dur_secs / 3600.0)::integer);
        due_amount := case when has_pending then inv.amount else bill_hours * sess.hourly_rate end;

        select coalesce(sum(amount), 0)::integer into unpaid_now
        from public.qpark_postpaid_bills where owner = owner_key and status = 'UNPAID';
        if unpaid_now + due_amount > 25000 then
          perform public.qpark_fail('Batas Bayar Nanti Rp25.000 terlampaui. Lunasi tagihan tertunda di tab Dompet terlebih dahulu.', 'postpaid_limit', 409);
        end if;

        if has_pending then
          inv_id := inv.id;
        else
          inv_id := public.qpark_id('INV');
          insert into public.qpark_invoices(id, session_id, kind, amount, hours, duration_seconds, issued_at, expires_at, state, window_id, paid_at)
          values (inv_id, sess.id, 'BASE', due_amount, bill_hours, dur_secs, moment, moment + interval '5 minutes', 'PENDING', null, null);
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
        set state = 'PAID', paid_at = moment, payment_method = 'BAYAR_NANTI', paid_by = owner_key
        where id = inv_id;

        select * into loc from public.qpark_locations where id = sess.location_id;
        bill_id := public.qpark_id('PBL');
        insert into public.qpark_postpaid_bills(id, owner, session_id, invoice_id, location_id, location_name, plate, amount, status, created_at)
        values (bill_id, owner_key, sess.id, inv_id, sess.location_id, coalesce(loc.name, 'QPark'), sess.plate, due_amount, 'UNPAID', moment);

        perform public.qpark_audit_event('PAY_LATER', bill_id, owner_key, moment, due_amount::text);
        replay := jsonb_build_object('session_id', sess.id, 'invoice_id', inv_id, 'bill_id', bill_id, 'deferred', true, 'amount', due_amount);
      end if;
      perform public.qpark_operation_save(op_key, 'pay_later', owner_key, p_body, replay, moment);
    end if;

    return replay
      || jsonb_build_object('session', public.qpark_session_view(replay->>'session_id', moment, true), 'server_time', public.qpark_epoch(moment))
      || public.qpark_postpaid_summary(owner_key);
  end if;

  -- 5. Settle Postpaid Bills (Bayar Nanti) via EWALLET or QR_SIMULASI
  if p_path = '/api/customer/postpaid/settle' and p_method = 'POST' then
    if owner_key is null then perform public.qpark_fail('Identitas pelanggan diperlukan.', 'customer_identity', 401); end if;
    op_key := p_body->>'operation_key';
    replay := public.qpark_operation_replay(op_key, 'postpaid_settle', owner_key, p_body);
    if replay is null then
      method_used := coalesce(nullif(p_body->>'method', ''), 'EWALLET');
      if method_used not in ('EWALLET', 'QR_SIMULASI') then
        perform public.qpark_fail('Pilih metode pelunasan Dompet QPark atau QRIS simulasi.', 'payment_method', 400);
      end if;
      bill_id := nullif(p_body->>'bill_id', '');
      select count(*)::integer, coalesce(sum(amount), 0)::integer
      into settled_cnt, total_settle
      from public.qpark_postpaid_bills
      where owner = owner_key and status = 'UNPAID' and (bill_id is null or id = bill_id);

      if settled_cnt = 0 then
        replay := jsonb_build_object('settled_count', 0, 'settled_amount', 0);
      else
        if method_used = 'EWALLET' then
          insert into public.qpark_wallets(owner, balance, updated_at) values (owner_key, 0, moment) on conflict (owner) do nothing;
          select balance into bal from public.qpark_wallets where owner = owner_key for update;
          if bal < total_settle then
            perform public.qpark_fail('Saldo Dompet QPark tidak mencukupi untuk melunasi tagihan tertunda.', 'insufficient_balance', 409);
          end if;
          new_bal := bal - total_settle;
          update public.qpark_wallets set balance = new_bal, updated_at = moment where owner = owner_key;
          tx_id := public.qpark_id('WLT');
          insert into public.qpark_wallet_transactions(id, owner, kind, amount, balance_after, description, reference_id, created_at)
          values (tx_id, owner_key, 'PAYMENT', total_settle, new_bal,
            'Pelunasan Bayar Nanti (' || settled_cnt || ' tagihan parkir)', op_key, moment);
        end if;
        update public.qpark_postpaid_bills
        set status = 'PAID', paid_at = moment, paid_method = method_used
        where owner = owner_key and status = 'UNPAID' and (bill_id is null or id = bill_id);
        perform public.qpark_audit_event('POSTPAID_SETTLED', owner_key, owner_key, moment, settled_cnt || ':' || total_settle || ':' || method_used);
        replay := jsonb_build_object('settled_count', settled_cnt, 'settled_amount', total_settle, 'method', method_used);
      end if;
      perform public.qpark_operation_save(op_key, 'postpaid_settle', owner_key, p_body, replay, moment);
    end if;

    select coalesce(balance, 0) into bal from public.qpark_wallets where owner = owner_key;
    return replay
      || jsonb_build_object('balance', coalesce(bal, 0), 'server_time', public.qpark_epoch(moment))
      || public.qpark_postpaid_summary(owner_key);
  end if;

  -- 6. Persist promo target (PARKING / EV / BOTH) on admin promo save
  if p_path = '/api/admin/promos' and p_method = 'POST' then
    result := public.qpark_request_v7(p_method, p_path, p_query, p_body, p_token);
    promo_target := upper(coalesce(nullif(p_body->>'target', ''), 'PARKING'));
    if promo_target not in ('PARKING', 'EV', 'BOTH') then promo_target := 'PARKING'; end if;
    if result->'promo'->>'id' is not null then
      update public.qpark_promos set target = promo_target where id = result->'promo'->>'id';
      return jsonb_set(result, '{promo,target}', to_jsonb(promo_target));
    end if;
    return result;
  end if;

  -- 7. Support Free EV Charge / EV Promo on /api/ev/book
  if p_path = '/api/ev/book' and p_method = 'POST' and nullif(p_body->>'promo_id', '') is not null then
    result := public.qpark_request_v7(p_method, p_path, p_query, p_body, p_token);
    bid := result->'booking'->>'id';
    if bid is not null then
      select * into promo_row from public.qpark_promos where id = p_body->>'promo_id';
      if found and promo_row.active and promo_row.location_id = result->'booking'->>'location_id'
         and promo_row.target in ('EV', 'BOTH') and moment >= promo_row.starts_at and moment <= promo_row.ends_at then
        raw_cost := (result->'booking'->>'estimated_cost')::integer;
        disc := case when promo_row.discount_type = 'PERCENT' then (raw_cost * promo_row.discount_value) / 100 else promo_row.discount_value end;
        final_cost := greatest(0, raw_cost - greatest(0, least(raw_cost, disc)));
        update public.qpark_ev_bookings
        set estimated_cost = final_cost, promo_id = promo_row.id, promo_title = promo_row.title
        where id = bid;
        result := jsonb_set(result, '{booking,estimated_cost}', to_jsonb(final_cost));
        result := jsonb_set(result, '{booking,promo_id}', to_jsonb(promo_row.id));
        result := jsonb_set(result, '{booking,promo_title}', to_jsonb(promo_row.title));
      end if;
    end if;
    return result;
  end if;

  -- 8. Ensure /api/capacity promos include target field
  if p_path = '/api/capacity' and p_method = 'GET' then
    result := public.qpark_request_v7(p_method, p_path, p_query, p_body, p_token);
    if result ? 'promos' then
      result := jsonb_set(
        result,
        '{promos}',
        coalesce((
          select jsonb_agg(jsonb_build_object(
            'id', p.id, 'location_id', p.location_id, 'location_name', l.name,
            'title', p.title, 'description', p.description, 'code', p.code,
            'discount_type', p.discount_type, 'discount_value', p.discount_value,
            'target', p.target,
            'starts_at', public.qpark_epoch(p.starts_at),
            'ends_at', public.qpark_epoch(p.ends_at),
            'active', p.active
          ) order by p.ends_at asc)
          from public.qpark_promos p join public.qpark_locations l on l.id = p.location_id
          where p.active and l.active and p.starts_at <= moment and p.ends_at >= moment
        ), '[]'::jsonb)
      );
    end if;
    return result;
  end if;

  return public.qpark_request_v7(p_method, p_path, p_query, p_body, p_token);
end;
$$;

revoke all on function public.qpark_request(text, text, jsonb, jsonb, text) from public;
grant execute on function public.qpark_request(text, text, jsonb, jsonb, text) to anon, authenticated;

commit;
