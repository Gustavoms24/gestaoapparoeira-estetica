# Security hardening — staged release
1. Exposure review, browser configuration and safe errors.
2. Database integrity, RLS and least privilege.
3. Controlled write API / RPC, authorization and immutable audit.
4. Abuse prevention, dependencies, operational security and backup.
5. Isolated negative tests, release and post-release checks.
Do not merge or apply SQL before the final coordinated release. Branch previews disabled in vercel.json. SQL is stored outside automatic migrations intentionally.
Current frontend uses publishable key only; never commit secret or service-role key, database passwords, JWTs or administrative tokens. CSP permits inline styles because dynamic chart bars use them; no inline scripts. Vite source maps off. Camera permission currently denied; review before photo feature. Repository visibility is public and must be changed by owner in settings; no access-control change made.
Before applying part 2: check existing records for items/client compatibility, test in isolated DB and preserve backup. Closed orders can only increase recorded payment, not edit service values. Corrections/estornos require dedicated audited operation later. The current API still has direct authenticated writes; trigger protects business rules after applied but revision compare is not yet mandatory for direct callers. Part 3 will address that.
Test plan: use two test accounts; anonymous select/insert denied; A cannot read/write B; attempt insert status=3, invalid totals, negative values, invalid plate, duplicate active plate, direct jump 0→3; verify server-generated timestamps and immutable delivered order; normal 0→1→2→3; payment <= total; no delete; verify app and headers, chart styles, Supabase network, all themes. Do not run destructive tests in production.
