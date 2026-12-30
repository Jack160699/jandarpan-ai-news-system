-- 1. Search-demand terms: evergreen Chhattisgarh topics + Google Trends (IN-CT), refreshed every 3 hours.
create table if not exists public.search_demand_terms (
  term text primary key,
  weight integer not null default 50,
  source text not null default 'evergreen',
  approx_traffic integer,
  expires_at timestamptz,
  updated_at timestamptz not null default now()
);
alter table public.search_demand_terms enable row level security;

insert into public.search_demand_terms (term, weight) values
 ('cgpsc',100),('सीजीपीएससी',100),('vyapam',100),('व्यापम',100),('cgbse',95),('admit card',95),('एडमिट कार्ड',95),
 ('भर्ती',95),('bharti',95),('vacancy',90),('वैकेंसी',90),('रिजल्ट',95),('answer key',85),('आंसर की',85),('परीक्षा',70),
 ('महतारी वंदन',100),('mahtari vandan',100),('धान खरीदी',100),('dhan kharidi',95),('कृषक उन्नति',90),('पीएम किसान',85),('pm kisan',85),
 ('पीएम आवास',85),('राशन कार्ड',85),('बिजली बिल',85),('आयुष्मान',70),('मौसम',90),('weather',85),('शीतलहर',90),('बारिश',70),('अलर्ट',60),
 ('ट्रेन',80),('ट्रेनें',80),('secr',80),('छुट्टी',85),('छुट्टियों',85),('अवकाश',85),('school holiday',85),('सोने के दाम',75),('सोना',45),('gold rate',75),
 ('पेट्रोल',65),('डीए',75),('महंगाई भत्ता',75),('तबादला',60),('तबादले',60),('नगर निगम चुनाव',70),('नक्सल',60),('शिक्षक',55),('हाईकोर्ट',50)
on conflict (term) do nothing;

create table if not exists public.search_trends_fetch (
  id bigint generated always as identity primary key, request_id bigint not null, requested_at timestamptz not null default now(), parsed_at timestamptz, items integer
);
alter table public.search_trends_fetch enable row level security;

create or replace function public.jd_trends_request() returns bigint
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v bigint;
begin
  if not public.jd_scheduler_enabled() then return null; end if;
  select net.http_get(url := 'https://trends.google.com/trending/rss?geo=IN-CT', timeout_milliseconds := 20000) into v;
  insert into public.search_trends_fetch(request_id) values (v);
  return v;
end $$;

create or replace function public.jd_trends_parse() returns integer
language plpgsql security definer set search_path to 'public','extensions' as $$
declare f record; n integer := 0;
begin
  select t.id, r.content, r.status_code into f from public.search_trends_fetch t join net._http_response r on r.id = t.request_id
   where t.parsed_at is null order by t.id desc limit 1;
  if not found or f.status_code <> 200 then return 0; end if;
  with items as (
    select m[1] as block from regexp_matches(f.content, '<item>(.*?)</item>', 'g') m
  ), parsed as (
    select lower(trim(replace(replace(replace(substring(block from '<title>(.*?)</title>'), '&amp;','&'), '&#39;',''''), '&quot;','"'))) as term,
           nullif(regexp_replace(coalesce(substring(block from '<ht:approx_traffic>(.*?)</ht:approx_traffic>'),''), '\D','','g'),'')::integer as traffic
      from items
  )
  insert into public.search_demand_terms(term, weight, source, approx_traffic, expires_at, updated_at)
  select distinct on (term) term, least(80, 40 + coalesce(traffic,0)/100), 'google_trends_in_ct', traffic, now() + interval '36 hours', now()
    from parsed where length(term) between 4 and 80 order by term, traffic desc nulls last
  on conflict (term) do update set approx_traffic = excluded.approx_traffic, expires_at = excluded.expires_at, updated_at = now(),
    weight = case when search_demand_terms.source = 'evergreen' then search_demand_terms.weight else excluded.weight end
    where search_demand_terms.source <> 'evergreen';
  get diagnostics n = row_count;
  update public.search_trends_fetch set parsed_at = now(), items = n where id = f.id;
  delete from public.search_demand_terms where expires_at < now();
  delete from public.search_trends_fetch where requested_at < now() - interval '14 days';
  return n;
end $$;

create or replace function public.jd_demand_weight(p_title text) returns integer
language sql stable set search_path to 'public' as $$
  select coalesce(max(weight), 0) from public.search_demand_terms t
   where (t.expires_at is null or t.expires_at > now()) and position(t.term in lower(coalesce(p_title, ''))) > 0
$$;

revoke all on function public.jd_trends_request(), public.jd_trends_parse(), public.jd_demand_weight(text) from public, anon, authenticated;
grant execute on function public.jd_demand_weight(text) to service_role;

select cron.schedule('jd-trends-request', '12 */3 * * *', $job$ select public.jd_trends_request(); $job$);
select cron.schedule('jd-trends-parse', '14 */3 * * *', $job$ select public.jd_trends_parse(); $job$);

-- 2. Candidate slate: Chhattisgarh stories with real source text qualify, most-searched topics first.
--    The 400-character evidence floor is unchanged. urgency_score is raised in the returned slate only.
create or replace function public.jd_editorial_candidate_events(
  p_since timestamptz, p_primary integer default 25, p_cg integer default 18, p_other integer default 5, p_updates integer default 3, p_min_evidence integer default 400)
returns table (grp text, id uuid, tenant_id uuid, canonical_title text, event_summary text, region text, category text, urgency_score numeric,
  source_count integer, signal_ids uuid[], coverage_slug text, coverage_headline text, cluster_confidence numeric, is_live boolean,
  coverage_status text, created_at timestamptz, updated_at timestamptz, evidence_chars integer)
language sql stable set search_path to 'public' as $$
  with recent as (
    select e.*,
           (e.canonical_title ~* '(रायपुर|raipur|दुर्ग|durg|भिलाई|bhilai|बिलासपुर|bilaspur|राजनांदगांव|राजनांदगाँव|rajnandgaon)'
            or coalesce(e.event_summary, '') ~* '(रायपुर|raipur|दुर्ग|durg|भिलाई|bhilai|बिलासपुर|bilaspur|राजनांदगांव|राजनांदगाँव|rajnandgaon)') as primary_match,
           exists (select 1 from public.generated_articles g where g.event_id = e.id) as has_article,
           coalesce((select sum(length(coalesce(s.raw_content, ''))) from public.news_signals s where s.id = any (e.signal_ids)), 0)::int as ev_chars,
           public.jd_demand_weight(e.canonical_title) as demand
      from public.news_events e
     where (e.created_at >= p_since or e.updated_at >= p_since) and e.coverage_status <> 'superseded'
  ), scored as (
    select r.*, case
        when coalesce(r.region,'') = 'chhattisgarh' and r.ev_chars >= p_min_evidence and r.demand > 0 then greatest(r.urgency_score, 60 + r.demand * 0.35)
        when coalesce(r.region,'') = 'chhattisgarh' and r.ev_chars >= 700 then greatest(r.urgency_score, 60)
        else r.urgency_score end as eff_urgency
      from recent r
  ), primary_g as (
    select 'primary'::text as g, r.* from scored r where not r.has_article and r.primary_match and r.ev_chars >= p_min_evidence
     order by r.demand desc, r.updated_at desc, r.id limit greatest(p_primary, 0)
  ), cg_g as (
    select 'cg'::text as g, r.* from scored r where not r.has_article and not r.primary_match and r.region = 'chhattisgarh' and r.ev_chars >= p_min_evidence
       and (r.source_count >= 2 or r.eff_urgency >= 60 or r.is_live)
     order by r.demand desc, r.eff_urgency desc, r.updated_at desc, r.id limit greatest(p_cg, 0)
  ), other_g as (
    select 'other'::text as g, r.* from scored r where not r.has_article and not r.primary_match and coalesce(r.region, '') <> 'chhattisgarh' and r.ev_chars >= p_min_evidence
       and (r.source_count >= 2 or r.urgency_score >= 60)
     order by r.demand desc, r.urgency_score desc, r.updated_at desc, r.id limit greatest(p_other, 0)
  ), updates_g as (
    select 'updates'::text as g, r.* from scored r where r.has_article and r.updated_at >= now() - interval '12 hours'
     order by r.updated_at desc, r.id limit greatest(p_updates, 0)
  ), unioned as (select * from primary_g union all select * from cg_g union all select * from other_g union all select * from updates_g)
  select u.g, u.id, u.tenant_id, u.canonical_title, left(u.event_summary, 400), u.region, u.category, least(100, u.eff_urgency),
         u.source_count, u.signal_ids, u.coverage_slug, u.coverage_headline, u.cluster_confidence, u.is_live,
         u.coverage_status, u.created_at, u.updated_at, u.ev_chars from unioned u;
$$;
revoke all on function public.jd_editorial_candidate_events(timestamptz, integer, integer, integer, integer, integer) from public, anon, authenticated;
grant execute on function public.jd_editorial_candidate_events(timestamptz, integer, integer, integer, integer, integer) to service_role;

-- 3. Article hygiene: tracking pixels are not photos; reading time was stored with broken encoding.
create or replace function public.jd_article_hygiene() returns trigger
language plpgsql set search_path to 'public' as $$
begin
  if new.hero_image_url ~* '(scorecardresearch\.com|doubleclick\.net|google-analytics\.com|facebook\.com/tr|/pixel(\.|\?)|1x1\.)' then new.hero_image_url := null; end if;
  if new.reading_time ~ '^\d+ ' and new.reading_time !~ '(मिनट|min read)$' then new.reading_time := split_part(new.reading_time, ' ', 1) || ' मिनट'; end if;
  return new;
end $$;
drop trigger if exists jd_article_hygiene_trg on public.generated_articles;
create trigger jd_article_hygiene_trg before insert or update of hero_image_url, reading_time on public.generated_articles
  for each row execute function public.jd_article_hygiene();
update public.generated_articles set hero_image_url = hero_image_url, reading_time = reading_time
 where hero_image_url ~* 'scorecardresearch\.com' or (reading_time ~ '^\d+ ' and reading_time !~ '(मिनट|min read)$');

-- 4. Owner decision 2026-12-31: the daily limit alerts, it no longer stops publishing. A runaway brake stays at 5x the limit.
alter table public.scheduler_control add column if not exists budget_alert_ack_until timestamptz;
create or replace function public.jd_scheduler_enabled() returns boolean
language sql stable security definer set search_path to 'public' as $$
  select coalesce((select enabled from public.scheduler_control where id = 1), false)
     and coalesce((select dispatches < dispatch_cap * 5 and worker_bytes < worker_bytes_cap * 5 from public.jd_daily_budget()), false)
$$;
create or replace function public.jd_budget_alert()
returns table (alert boolean, acknowledged boolean, dispatches bigint, dispatch_cap integer, worker_gb numeric, worker_gb_cap numeric, db_gb numeric, stories_today bigint)
language sql stable security definer set search_path to 'public' as $$
  select (not b.within_budget or pg_database_size(current_database()) > 7e9) and coalesce(c.budget_alert_ack_until, '-infinity') < now(),
         coalesce(c.budget_alert_ack_until, '-infinity') >= now(), b.dispatches, b.dispatch_cap,
         round(b.worker_bytes / 1e9, 2), round(b.worker_bytes_cap / 1e9, 2), round((pg_database_size(current_database()) / 1e9)::numeric, 2),
         (select count(*) from public.generated_articles g where g.created_at >= date_trunc('day', now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata')
    from public.jd_daily_budget() b, public.scheduler_control c where c.id = 1
$$;
revoke all on function public.jd_budget_alert() from public, anon, authenticated;
grant execute on function public.jd_budget_alert() to service_role;

-- 5. Every sign-up gets a reader profile from the database itself, so user counts never depend on the browser.
create or replace function public.jd_reader_profile_on_signup() returns trigger
language plpgsql security definer set search_path to 'public' as $$
begin
  insert into public.reader_profiles(user_id, display_name, avatar_url, provider_display_name, provider_avatar_url)
  values (new.id, left(coalesce(new.raw_user_meta_data->>'full_name', new.raw_user_meta_data->>'name', 'Reader'), 80),
          coalesce(new.raw_user_meta_data->>'avatar_url', new.raw_user_meta_data->>'picture'),
          coalesce(new.raw_user_meta_data->>'full_name', new.raw_user_meta_data->>'name'),
          coalesce(new.raw_user_meta_data->>'avatar_url', new.raw_user_meta_data->>'picture'))
  on conflict (user_id) do nothing;
  return new;
exception when others then
  return new; -- never block a sign-up
end $$;
revoke all on function public.jd_reader_profile_on_signup() from public, anon, authenticated;
drop trigger if exists jd_reader_profile_on_signup_trg on auth.users;
create trigger jd_reader_profile_on_signup_trg after insert on auth.users for each row execute function public.jd_reader_profile_on_signup();
