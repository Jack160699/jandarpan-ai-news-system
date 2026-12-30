-- Migration 105: keep clustering inside the Edge CPU limit, cut idle translation reads, enforce a daily budget.
--
-- 1. cluster-worker died with "CPU Time exceeded" (2 s limit) whenever recent events existed: 120 signals x 100 events per run.
--    Cap the batch in the database (no redeploy). 20 signals x 480 runs/day = 9,600/day, vs ~1,500 signals/day of supply.
create or replace function public.jd_unclustered_signals(p_since timestamptz, p_limit integer default 20)
returns table (
  id uuid, source text, provider text, title text, raw_content text, article_url text, published_at timestamptz,
  category text, region text, language text, geo_metadata jsonb, created_at timestamptz
)
language sql
stable
as $$
  select s.id, s.source, s.provider, s.title, left(s.raw_content, 2000), s.article_url, s.published_at,
         s.category, s.region, s.language, s.geo_metadata, s.created_at
    from public.news_signals s
   where (s.published_at >= p_since or (s.published_at is null and s.created_at >= p_since))
     and not exists (select 1 from public.news_event_signal_claims c where c.signal_id = s.id)
   order by s.published_at desc nulls last, s.id
   limit greatest(1, least(coalesce(p_limit, 20), 20));
$$;
revoke all on function public.jd_unclustered_signals(timestamptz, integer) from public, anon, authenticated;
grant execute on function public.jd_unclustered_signals(timestamptz, integer) to service_role;

-- 2. Daily budget for scheduled work (UTC day). Reader traffic is not measured here.
alter table public.scheduler_control
  add column if not exists daily_dispatch_cap integer not null default 20000,
  add column if not exists daily_worker_egress_cap_bytes bigint not null default 3500000000;

create index if not exists scheduler_dispatch_log_dispatched_idx on public.scheduler_dispatch_log (dispatched_at desc);

create or replace function public.jd_daily_budget()
returns table (dispatches bigint, dispatch_cap integer, worker_bytes numeric, worker_bytes_cap bigint, within_budget boolean)
language sql
stable
security definer
set search_path to 'public'
as $$
  with d as (select date_trunc('day', now() at time zone 'UTC') at time zone 'UTC' as t0),
  c as (select daily_dispatch_cap, daily_worker_egress_cap_bytes from public.scheduler_control where id = 1),
  n as (select count(*) as v from public.scheduler_dispatch_log l, d where l.dispatched_at >= d.t0 and l.request_id is not null),
  b as (select coalesce(sum((r.metadata -> 'egress' ->> 'bytes')::numeric), 0) as v from public.ops_cron_runs r, d where r.created_at >= d.t0)
  select n.v, c.daily_dispatch_cap, b.v, c.daily_worker_egress_cap_bytes,
         n.v < c.daily_dispatch_cap and b.v < c.daily_worker_egress_cap_bytes
    from n, b, c;
$$;
revoke all on function public.jd_daily_budget() from public, anon, authenticated;
grant execute on function public.jd_daily_budget() to service_role;

-- The dispatcher already asks this function before every job; it now also says no once today's budget is spent.
create or replace function public.jd_scheduler_enabled()
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $$
  select coalesce((select enabled from public.scheduler_control where id = 1), false)
     and coalesce((select within_budget from public.jd_daily_budget()), false)
$$;

-- 3. Translation read ~2.4 MB per wake, 720 wakes/day, mostly with nothing to do. Every 10 minutes is enough.
select cron.alter_job(jobid, schedule := '*/10 * * * *') from cron.job where jobname = 'jd-edge-translation';
