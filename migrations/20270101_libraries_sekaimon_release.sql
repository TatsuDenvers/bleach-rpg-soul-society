-- Libraries, Sekaimon and release workflow
create table if not exists public.institutional_library_records (
 id uuid primary key default gen_random_uuid(),
 library_scope text not null check (library_scope in ('division10_public','central46_restricted')),
 title text not null, body text not null, category text not null default 'Documento',
 source_label text, created_by uuid not null, created_at timestamptz not null default now()
);
alter table public.institutional_library_records enable row level security;
grant select,insert,update,delete on public.institutional_library_records to authenticated;
create policy institutional_library_read on public.institutional_library_records for select to authenticated using (
 library_scope='division10_public' or (library_scope='central46_restricted' and ((select private.is_admin()) or exists(select 1 from public.central_council_roles r where r.user_id=(select auth.uid()) and r.active=true)));
create policy institutional_library_write on public.institutional_library_records for insert to authenticated with check (
 (select private.is_admin()) or (library_scope='division10_public' and exists(select 1 from public.division_memberships d where d.user_id=(select auth.uid()) and d.division_name='Divisão 10')) or (library_scope='central46_restricted' and exists(select 1 from public.central_council_roles r where r.user_id=(select auth.uid()) and r.active=true)));
create policy institutional_library_manage on public.institutional_library_records for all to authenticated using ((select private.is_admin())) with check ((select private.is_admin()));

create table if not exists public.sekaimon_state (
 id integer primary key default 1 check(id=1), is_open boolean not null default false,
 opened_by uuid, opened_at timestamptz, seal_released boolean not null default false,
 seal_released_by uuid, seal_released_at timestamptz, updated_at timestamptz not null default now());
insert into public.sekaimon_state(id) values(1) on conflict(id) do nothing;
alter table public.sekaimon_state enable row level security;
grant select,insert,update,delete on public.sekaimon_state to authenticated;
create policy sekaimon_state_read on public.sekaimon_state for select to authenticated using(true);
create policy sekaimon_state_admin_manage on public.sekaimon_state for all to authenticated using ((select private.is_admin()) or exists(select 1 from public.division_memberships d where d.user_id=(select auth.uid()) and d.division_name='Divisão 1' and d.rank_name='Capitão Geral')) with check ((select private.is_admin()) or exists(select 1 from public.division_memberships d where d.user_id=(select auth.uid()) and d.division_name='Divisão 1' and d.rank_name='Capitão Geral'));

create table if not exists public.sekaimon_transits (
 id uuid primary key default gen_random_uuid(), user_id uuid not null,
 direction text not null check(direction in ('outbound','returning')), passed_at timestamptz not null default now());
alter table public.sekaimon_transits enable row level security;
grant select,insert,delete on public.sekaimon_transits to authenticated;
create policy sekaimon_transits_read on public.sekaimon_transits for select to authenticated using ((select private.is_admin()) or exists(select 1 from public.division_memberships d where d.user_id=(select auth.uid()) and d.division_name='Divisão 1' and d.rank_name='Capitão Geral') or user_id=(select auth.uid()));
create policy sekaimon_transits_insert on public.sekaimon_transits for insert to authenticated with check (user_id=(select auth.uid()) and exists(select 1 from public.sekaimon_state s where s.id=1 and s.is_open=true and s.seal_released=true));
create policy sekaimon_transits_delete on public.sekaimon_transits for delete to authenticated using (user_id=(select auth.uid()) or (select private.is_admin()) or exists(select 1 from public.division_memberships d where d.user_id=(select auth.uid()) and d.division_name='Divisão 1' and d.rank_name='Capitão Geral'));
create unique index if not exists sekaimon_one_active_transit_per_user on public.sekaimon_transits(user_id);

create or replace function public.prison_release(p_record uuid, p_restore_division boolean default true)
returns void language plpgsql security definer set search_path to '' as $function$
declare r public.prison_records%rowtype; c public.central_cases%rowtype;
begin
 select * into r from public.prison_records where id=p_record and status='active' for update;
 if not found then raise exception 'Prisioneiro ativo não encontrado.'; end if;
 if not (select private.is_admin()) and not (r.prison_type in ('maggot_nest','muken') and (select private.is_division_lead('Divisão 2'))) and not (r.prison_type='division6' and (select private.is_division_lead('Divisão 6'))) then raise exception 'Somente a liderança responsável pela prisão pode liberar este prisioneiro.'; end if;
 if r.case_id is not null then
  select * into c from public.central_cases where id=r.case_id;
  if found then
   insert into public.institutional_library_records(library_scope,title,body,category,source_label,created_by)
   values('division10_public','Sentença cumprida · '||coalesce(c.accused_name,'Shinigami'),'Processo: '||coalesce(c.report_title,'—')||E'\nInfração: '||coalesce(c.verdict_reason,r.offense,'—')||E'\nSentença cumprida: '||coalesce(c.sentence,r.sentence,'—')||E'\nGravidade: '||coalesce(c.severity,r.severity,'—')||E'\nSituação: liberdade concedida.','Sentença cumprida','Central 46',(select auth.uid()));
  else
   insert into public.institutional_library_records(library_scope,title,body,category,source_label,created_by)
   values('division10_public','Sentença cumprida · Shinigami','Infração: '||r.offense||E'\nSentença cumprida: '||r.sentence||E'\nGravidade: '||r.severity||E'\nSituação: liberdade concedida.','Sentença cumprida','Custódia especial',(select auth.uid()));
  end if;
 else
  insert into public.institutional_library_records(library_scope,title,body,category,source_label,created_by)
  values('division10_public','Sentença cumprida · Shinigami','Infração: '||r.offense||E'\nSentença cumprida: '||r.sentence||E'\nGravidade: '||r.severity||E'\nSituação: liberdade concedida.','Sentença cumprida','Custódia especial',(select auth.uid()));
 end if;
 if p_restore_division and r.previous_division is not null and r.previous_rank is not null and r.previous_division <> 'Divisão 6' then
  insert into public.division_memberships(user_id,division_name,rank_name,updated_at,updated_by) values(r.user_id,r.previous_division,r.previous_rank,now(),(select auth.uid())) on conflict(user_id) do nothing;
 end if;
 delete from public.prison_records where id=p_record;
 if r.case_id is not null then delete from public.central_cases where id=r.case_id; end if;
end; $function$;
