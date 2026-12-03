begin;

-- Seed additional demo parking locations, Pengelola & Petugas accounts per location, and active promos.
-- Safe to run once or multiple times (ON CONFLICT DO NOTHING).

insert into public.qpark_locations(id, name, address, car_capacity, motor_capacity, car_rate, motor_rate, ev_capacity, ev_rate, active)
values
  ('LOC-3', 'QPark Plaza Malioboro', 'Jl. Malioboro No. 88, Yogyakarta', 30, 50, 5000, 2000, 8, 10000, true),
  ('LOC-4', 'QPark Stasiun Tugu Hub', 'Jl. Margo Utomo No. 12', 25, 40, 6000, 2000, 6, 9000, true),
  ('LOC-5', 'QPark Ruko Kuliner Kaliurang', 'Jl. Kaliurang KM 6,5', 12, 35, 4000, 2000, 2, 8000, true),
  ('LOC-6', 'QPark RS Sentra Medika', 'Jl. Ringroad Utara No. 21', 40, 60, 5000, 2000, 4, 10000, true)
on conflict (id) do nothing;

insert into public.qpark_staff(username, password_hash, role, active, location_id)
values
  ('pengelola_c', extensions.crypt('pengelola123', extensions.gen_salt('bf')), 'ADMIN', true, 'LOC-3'),
  ('petugas_c',   extensions.crypt('petugas123',   extensions.gen_salt('bf')), 'PETUGAS', true, 'LOC-3'),
  ('pengelola_d', extensions.crypt('pengelola123', extensions.gen_salt('bf')), 'ADMIN', true, 'LOC-4'),
  ('petugas_d',   extensions.crypt('petugas123',   extensions.gen_salt('bf')), 'PETUGAS', true, 'LOC-4'),
  ('pengelola_e', extensions.crypt('pengelola123', extensions.gen_salt('bf')), 'ADMIN', true, 'LOC-5'),
  ('petugas_e',   extensions.crypt('petugas123',   extensions.gen_salt('bf')), 'PETUGAS', true, 'LOC-5'),
  ('pengelola_f', extensions.crypt('pengelola123', extensions.gen_salt('bf')), 'ADMIN', true, 'LOC-6'),
  ('petugas_f',   extensions.crypt('petugas123',   extensions.gen_salt('bf')), 'PETUGAS', true, 'LOC-6')
on conflict (username) do nothing;

insert into public.qpark_promos(id, location_id, title, description, code, discount_type, discount_value, starts_at, ends_at, active, created_by)
values
  ('PRM-SEED-3', 'LOC-3', 'Diskon Wisata Malioboro 25%', 'Potongan 25% parkir di QPark Plaza Malioboro pakai Dompet QPark.', 'MALIO25', 'PERCENT', 25, now() - interval '1 hour', now() + interval '30 days', true, 'SYSTEM'),
  ('PRM-SEED-4', 'LOC-5', 'Gratis Rp2.000 Kuliner Malam', 'Hemat Rp2.000 untuk pengunjung ruko kuliner Kaliurang.', 'KULINER2K', 'FIXED', 2000, now() - interval '1 hour', now() + interval '30 days', true, 'SYSTEM')
on conflict (id) do nothing;

commit;
