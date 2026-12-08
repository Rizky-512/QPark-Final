begin;

-- Peer Validation Safeguards Update:
-- 1. Bayar Nanti: max 1 active bill, 1x24h due_at, auto-debit on wallet top-up, auto-block entry when overdue > 24h
-- 2. Customer active phone number (`qpark_customer_phones`)
-- 3. Officer quick exit completion for already-paid sessions (`/api/officer/quick-complete`)

alter table public.qpark_postpaid_bills add column if not exists due_at timestamptz;
update public.qpark_postpaid_bills
set due_at = created_at + interval '24 hours'
where due_at is null;

create table if not exists public.qpark_customer_phones (
  owner text primary key,
  phone text not null,
  updated_at timestamptz not null default now()
);
alter table public.qpark_customer_phones enable row level security;
revoke all on public.qpark_customer_phones from anon, authenticated;

-- Update qpark_postpaid_summary to include due_at, overdue flags, and registered phone
create or replace function public.qpark_postpaid_summary(p_owner text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  moment timestamptz := clock_timestamp();
  bills jsonb;
  unpaid_total integer;
  unpaid_cnt integer;
  overdue_cnt integer;
  overdue_amt integer;
  phone_val text;
begin
  select phone into phone_val from public.qpark_customer_phones where owner = p_owner;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', b.id, 'session_id', b.session_id, 'invoice_id', b.invoice_id,
    'location_id', b.location_id, 'location_name', b.location_name,
    'plate', b.plate, 'amount', b.amount, 'status', b.status,
    'created_at', public.qpark_epoch(b.created_at),
    'due_at', public.qpark_epoch(coalesce(b.due_at, b.created_at + interval '24 hours')),
    'overdue', (b.status = 'UNPAID' and coalesce(b.due_at, b.created_at + interval '24 hours') <= moment),
    'paid_at', public.qpark_epoch(b.paid_at), 'paid_method', b.paid_method
  ) order by (b.status = 'UNPAID') desc, b.created_at desc), '[]'::jsonb),
  coalesce(sum(b.amount) filter (where b.status = 'UNPAID'), 0)::integer,
  coalesce(count(*) filter (where b.status = 'UNPAID'), 0)::integer,
  coalesce(count(*) filter (where b.status = 'UNPAID' and coalesce(b.due_at, b.created_at + interval '24 hours') <= moment), 0)::integer,
  coalesce(sum(b.amount) filter (where b.status = 'UNPAID' and coalesce(b.due_at, b.created_at + interval '24 hours') <= moment), 0)::integer
  into bills, unpaid_total, unpaid_cnt, overdue_cnt, overdue_amt
  from public.qpark_postpaid_bills b
  where b.owner = p_owner;

  return jsonb_build_object(
    'phone', phone_val,
    'postpaid_limit', 25000,
    'postpaid_total', coalesce(unpaid_total, 0),
    'postpaid_unpaid_count', coalesce(unpaid_cnt, 0),
    'postpaid_overdue_count', coalesce(overdue_cnt, 0),
    'postpaid_overdue_amount', coalesce(overdue_amt, 0),
    'postpaid_bills', bills
  );
end;
$$;
revoke all on function public.qpark_postpaid_summary(text) from public, anon, authenticated;

-- Idempotently wrap qpark_request -> qpark_request_v8
do $$
begin
  if not exists (
    select 1 from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname = 'qpark_request_v8'
  ) then
    alter function public.qpark_request(text, text, jsonb, jsonb, text) rename to qpark_request_v8;
    revoke all on function public.qpark_request_v8(text, text, jsonb, jsonb, text) from public, anon, authenticated;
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
<<v9_api>>
declare
  moment timestamptz := clock_timestamp();
  owner_key text;
  staff_id uuid;
  staff public.qpark_staff%rowtype;
  result jsonb;
  norm_plate text;
  reg_owner text;
  overdue_cnt integer := 0;
  overdue_amt integer := 0;
  earliest_due timestamptz;
  unpaid_cnt integer := 0;
  bill_rec record;
  bal integer := 0;
  debited_total integer := 0;
  debited_cnt integer := 0;
  tx_id text;
  raw_phone text;
  norm_phone text;
  sid text;
  sess public.qpark_parking_sessions%rowtype;
  view_json jsonb;
  op_key text;
  replay jsonb;
  txs_json jsonb;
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

  -- 1. Save active phone number for Bayar Nanti verification
  if p_path = '/api/customer/phone' and p_method = 'POST' then
    if owner_key is null then perform public.qpark_fail('Identitas pelanggan diperlukan.', 'customer_identity', 401); end if;
    raw_phone := regexp_replace(trim(coalesce(p_body->>'phone', '')), '[^0-9+]', '', 'g');
    if raw_phone like '+62%' then
      norm_phone := '0' || substr(raw_phone, 4);
    elsif raw_phone like '62%' and length(raw_phone) >= 11 then
      norm_phone := '0' || substr(raw_phone, 3);
    else
      norm_phone := raw_phone;
    end if;
    if norm_phone !~ '^08[0-9]{7,12}$' then
      perform public.qpark_fail('Format nomor HP tidak valid. Gunakan nomor Indonesia aktif (08xxxxxxxxxx).', 'phone', 400);
    end if;
    insert into public.qpark_customer_phones(owner, phone, updated_at)
    values (owner_key, norm_phone, moment)
    on conflict (owner) do update set phone = excluded.phone, updated_at = excluded.updated_at;
    perform public.qpark_audit_event('PHONE_UPDATED', owner_key, owner_key, moment, right(norm_phone, 4));
    return jsonb_build_object('phone', norm_phone, 'server_time', public.qpark_epoch(moment))
      || public.qpark_postpaid_summary(owner_key);
  end if;

  -- 2. Enforce max 1 active Bayar Nanti bill + stamp 1x24h due_at
  if p_path = '/api/customer/pay-later' and p_method = 'POST' then
    if owner_key is null then perform public.qpark_fail('Identitas pelanggan diperlukan.', 'customer_identity', 401); end if;
    select count(*)::integer into unpaid_cnt
    from public.qpark_postpaid_bills
    where owner = owner_key and status = 'UNPAID';
    if unpaid_cnt >= 1 then
      perform public.qpark_fail('Masih ada 1 tagihan Bayar Nanti berjalan yang belum lunas. Lunasi terlebih dahulu di tab Dompet (atau Top Up untuk auto-debit).', 'postpaid_active_limit', 409);
    end if;
    result := public.qpark_request_v8(p_method, p_path, p_query, p_body, p_token);
    if result->>'bill_id' is not null then
      update public.qpark_postpaid_bills
      set due_at = created_at + interval '24 hours'
      where id = result->>'bill_id' and due_at is null;
      return result || public.qpark_postpaid_summary(owner_key);
    end if;
    return result;
  end if;

  -- 3. Auto-debit unpaid Bayar Nanti bills immediately upon Dompet QPark top-up
  if p_path = '/api/wallet/topup' and p_method = 'POST' then
    result := public.qpark_request_v8(p_method, p_path, p_query, p_body, p_token);
    if owner_key is not null then
      select balance into bal from public.qpark_wallets where owner = owner_key for update;
      bal := coalesce(bal, 0);
      for bill_rec in
        select * from public.qpark_postpaid_bills
        where owner = owner_key and status = 'UNPAID'
        order by created_at asc
        for update
      loop
        exit when bal < bill_rec.amount;
        bal := bal - bill_rec.amount;
        debited_total := debited_total + bill_rec.amount;
        debited_cnt := debited_cnt + 1;
        update public.qpark_wallets set balance = bal, updated_at = moment where owner = owner_key;
        update public.qpark_postpaid_bills
        set status = 'PAID', paid_at = moment, paid_method = 'AUTO_DEBIT_TOPUP'
        where id = bill_rec.id;
        tx_id := public.qpark_id('WLT');
        insert into public.qpark_wallet_transactions(id, owner, kind, amount, balance_after, description, reference_id, created_at)
        values (tx_id, owner_key, 'PAYMENT', bill_rec.amount, bal,
          'Auto-debit pelunasan Bayar Nanti · ' || bill_rec.plate || ' (' || bill_rec.location_name || ')',
          bill_rec.id, moment);
        perform public.qpark_audit_event('POSTPAID_AUTO_DEBIT', bill_rec.id, owner_key, moment, bill_rec.amount::text);
      end loop;

      select coalesce(jsonb_agg(jsonb_build_object(
        'id', t.id, 'kind', t.kind, 'amount', t.amount, 'balance_after', t.balance_after,
        'description', t.description, 'reference_id', t.reference_id,
        'created_at', public.qpark_epoch(t.created_at)
      ) order by t.created_at desc, t.id desc), '[]'::jsonb)
      into txs_json
      from (select * from public.qpark_wallet_transactions where owner = owner_key order by created_at desc, id desc limit 50) t;

      return result
        || jsonb_build_object(
          'balance', bal,
          'transactions', txs_json,
          'auto_debited_amount', debited_total,
          'auto_debited_count', debited_cnt
        )
        || public.qpark_postpaid_summary(owner_key);
    end if;
    return result;
  end if;

  -- 4. Officer plate lookup: surface overdue (>24h) Bayar Nanti auto-block status
  if p_path = '/api/officer/vehicle-type' and p_method = 'GET' then
    result := public.qpark_request_v8(p_method, p_path, p_query, p_body, p_token);
    norm_plate := public.qpark_plate(p_query->>'plate');
    select owner into reg_owner from public.qpark_vehicle_categories where plate = norm_plate limit 1;
    if reg_owner is not null then
      select count(*)::integer, coalesce(sum(amount), 0)::integer, min(coalesce(due_at, created_at + interval '24 hours'))
      into overdue_cnt, overdue_amt, earliest_due
      from public.qpark_postpaid_bills
      where owner = reg_owner and status = 'UNPAID'
        and coalesce(due_at, created_at + interval '24 hours') <= moment;
    end if;
    return result || jsonb_build_object(
      'blocked', (overdue_cnt > 0),
      'overdue_postpaid_count', coalesce(overdue_cnt, 0),
      'overdue_postpaid_amount', coalesce(overdue_amt, 0),
      'overdue_due_at', public.qpark_epoch(earliest_due)
    );
  end if;

  -- 5. Officer entry: auto-block vehicle if registered owner has overdue (>24h) Bayar Nanti bill
  if p_path = '/api/officer/entry' and p_method = 'POST' then
    norm_plate := public.qpark_plate(p_body->>'plate');
    select owner into reg_owner from public.qpark_vehicle_categories where plate = norm_plate limit 1;
    if reg_owner is not null then
      select count(*)::integer, coalesce(sum(amount), 0)::integer
      into overdue_cnt, overdue_amt
      from public.qpark_postpaid_bills
      where owner = reg_owner and status = 'UNPAID'
        and coalesce(due_at, created_at + interval '24 hours') <= moment;
      if overdue_cnt > 0 then
        perform public.qpark_fail(
          'Akses masuk diblokir: pemilik nopol memiliki tunggakan Bayar Nanti melewati batas 1×24 jam (Rp' || overdue_amt::text || '). Lunasi di aplikasi QPark (otomatis terpotong saat Top Up).',
          'postpaid_overdue',
          409
        );
      end if;
    end if;
    return public.qpark_request_v8(p_method, p_path, p_query, p_body, p_token);
  end if;

  -- 6. Officer quick exit completion for already-paid sessions (accurate slot release)
  if p_path = '/api/officer/quick-complete' and p_method = 'POST' then
    staff_id := public.qpark_staff_for_token(p_token, moment, false);
    select * into staff from public.qpark_staff where id = staff_id;
    perform public.qpark_maintain(moment);
    op_key := p_body->>'operation_key';
    replay := public.qpark_operation_replay(op_key, 'quick_complete', staff_id::text, p_body);
    if replay is null then
      sid := p_body->>'session_id';
      select * into sess from public.qpark_parking_sessions where id = sid for update;
      if not found then perform public.qpark_fail('Sesi parkir tidak ditemukan.', 'not_found', 404); end if;
      if staff.role <> 'SUPERADMIN' and coalesce(staff.location_id, 'LOC-DEFAULT') <> sess.location_id then
        perform public.qpark_fail('Kendaraan ini terdaftar di lokasi parkir lain.', 'location_mismatch', 403);
      end if;
      if sess.state <> 'COMPLETED' then
        view_json := public.qpark_session_view(sess.id, moment, false);
        if view_json->>'window_status' <> 'VALID' then
          perform public.qpark_fail('Tiket belum lunas atau batas waktu keluar sudah habis.', 'not_paid', 409);
        end if;
        update public.qpark_authorizations set state = 'COMPLETED' where session_id = sess.id and state = 'ACTIVE';
        update public.qpark_parking_sessions set state = 'COMPLETED', exited_at = moment, exited_by = staff_id where id = sess.id;
        perform public.qpark_audit_event('EXIT', sess.id, staff_id::text, moment, 'QUICK_COMPLETE');
      end if;
      replay := jsonb_build_object('session_id', sess.id, 'completed', true);
      perform public.qpark_operation_save(op_key, 'quick_complete', staff_id::text, p_body, replay, moment);
    end if;
    return replay || jsonb_build_object(
      'session', public.qpark_session_view(replay->>'session_id', moment, false),
      'server_time', public.qpark_epoch(moment)
    );
  end if;

  return public.qpark_request_v8(p_method, p_path, p_query, p_body, p_token);
end;
$$;

revoke all on function public.qpark_request(text, text, jsonb, jsonb, text) from public;
grant execute on function public.qpark_request(text, text, jsonb, jsonb, text) to anon, authenticated;

commit;
