# Aroeira Gestão
Mobile pre-MVP 0.1.0-alpha. npm install; npm run dev; npm run build. Dados operacionais no Supabase, sem importação automática de demonstração. Capacitor apenas configuração preliminar.

Cloud mode: configure VITE_SUPABASE_URL and VITE_SUPABASE_PUBLISHABLE_KEY. Create a confirmed user in Supabase Authentication; sign in with that account on each device. Orders are isolated by user. Local demo orders are not automatically imported. Never use service_role in frontend.

Security release instructions: security/README.md.

Cycle 1 foundation: schema/README.md. Registry tables are prepared, not yet editable in the application.
