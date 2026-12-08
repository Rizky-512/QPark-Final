begin;

-- Free-Flow Plate Exit & Customer Exit Simulation (Slot +1 without exit QR / barrier gate)
do $$
begin
  if to_regprocedure('public.qpark_request_v9(text,text,jsonb,jsonb,text)') is null then
    alter function public.qpark_request(text, text, jsonb, jsonb, text)
      rename to qpark_request_v9;
    revoke all on function public.qpark_request_v9(text, text, jsonb, jsonb, text) from public, anon, authenticated;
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
  op_key text;
  replay jsonb;
  sid text;
  sess public.qpark_parking_sessions%rowtype;
  owns_session boolean := false;
  view_json jsonb;
begin
  if p_path = '/api/customer/simulate-exit' and p_method = 'POST' then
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

    if owner_key is null then
      perform public.qpark_fail('Identitas pelanggan diperlukan.', 'customer_identity', 401);
    end if;

    perform public.qpark_maintain(moment);
    op_key := p_body->>'operation_key';
    replay := public.qpark_operation_replay(op_key, 'customer_simulate_exit', owner_key, p_body);
    if replay is null then
      sid := p_body->>'session_id';
      select * into sess from public.qpark_parking_sessions where id = sid for update;
      if not found then
        perform public.qpark_fail('Sesi parkir tidak ditemukan.', 'not_found', 404);
      end if;

      select (
        exists(select 1 from public.qpark_customer_links where session_id = sess.id and owner = owner_key)
        or exists(select 1 from public.qpark_vehicle_categories where plate = sess.plate and owner = owner_key)
      ) into owns_session;

      if not owns_session then
        perform public.qpark_fail('Tiket parkir ini bukan milik akun Anda.', 'forbidden', 403);
      end if;

      if sess.state <> 'COMPLETED' then
        view_json := public.qpark_session_view(sess.id, moment, false);
        if view_json->>'window_status' <> 'VALID' then
          perform public.qpark_fail('Selesaikan pembayaran atau aktifkan Bayar Nanti sebelum keluar.', 'not_paid', 409);
        end if;
        update public.qpark_authorizations set state = 'COMPLETED' where session_id = sess.id and state = 'ACTIVE';
        update public.qpark_parking_sessions set state = 'COMPLETED', exited_at = moment, exited_by = null where id = sess.id;
        perform public.qpark_audit_event('EXIT', sess.id, owner_key, moment, 'FREEFLOW_SIMULATED');
      end if;

      replay := jsonb_build_object('session_id', sess.id, 'completed', true);
      perform public.qpark_operation_save(op_key, 'customer_simulate_exit', owner_key, p_body, replay, moment);
    end if;

    return replay || jsonb_build_object(
      'session', public.qpark_session_view(replay->>'session_id', moment, false),
      'server_time', public.qpark_epoch(moment)
    );
  end if;

  return public.qpark_request_v9(p_method, p_path, p_query, p_body, p_token);
end;
$$;

revoke all on function public.qpark_request(text, text, jsonb, jsonb, text) from public;
grant execute on function public.qpark_request(text, text, jsonb, jsonb, text) to anon, authenticated;

commit;
