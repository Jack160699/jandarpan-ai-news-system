# Jan Darpan backend on Oracle Cloud Always Free

Why: hosted Supabase Free caps egress at 5 GB + 5 GB cached per month; Jan Darpan needs more.
Oracle Always Free gives an Ampere VM (2 OCPU / 12 GB RAM), 200 GB block storage and 10 TB/month
outbound transfer. We run the open-source Supabase stack on it, so the Next.js code is unchanged —
only three Vercel env vars change.

1. Oracle: create an Ampere A1 VM (VM.Standard.A1.Flex, 2 OCPU, 12 GB, Ubuntu 24.04, 150 GB boot volume).
   In the VCN security list allow inbound TCP 80 and 443.
2. DNS: add an A record `db.jandarpan.news` → the VM's public IP.
3. On the VM: `sudo DOMAIN=db.jandarpan.news EMAIL=<you> bash infra/oracle/bootstrap.sh`
4. Copy data: `sudo OLD_DB_URL='<old Supabase session-pooler URL>' bash infra/oracle/migrate.sh`
5. Vercel → newspaper-motion → env (Production): set NEXT_PUBLIC_SUPABASE_URL, NEXT_PUBLIC_SUPABASE_ANON_KEY,
   SUPABASE_SERVICE_ROLE_KEY from `/opt/jandarpan-db/.env`; redeploy.
6. GitHub → Actions: re-enable "Enterprise Workers" and "Editorial Orchestration".
