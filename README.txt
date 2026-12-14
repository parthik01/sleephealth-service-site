SleepHealth Solutions Portal (Meril)
====================================
One website with two separate sections:
  - Tasks    : task management (assign, accept, progress, submit, review/approve, concerns, comments, notifications)
  - Service  : PAP device service tickets (CPAP / BiPAP / COPD), customer complaint register (CAPA),
               issue library, products, photos, history
Works on desktop and phone. Data is stored in Supabase (PostgreSQL) with row-level security.

FILES
  index.html                 the website (single file)
  config.js                  Supabase Project URL + publishable (anon) key. NEVER put the service_role / secret key here.
  SleepHealth_Logo_Color.svg / .png, Meril_Logo_Color.svg   logos
  main.js, package.json      optional Windows desktop app (Electron)

DATABASE (run in Supabase > SQL Editor, in this order)
  New Supabase project:
    1. database_setup.sql            builds the service-ticket database (edit the FIRST ADMIN line at the end first)
    2. task_management.sql           adds the task-management system and employee hierarchy
  Existing project (already set up before):
    run any upgrade you have not run yet:
      database_audit_upgrade.sql, database_app_ticket_fields_upgrade.sql,
      database_ticket_complaint_upgrade.sql, database_service_ticket_security_upgrade.sql,
      database_complaint_number_upgrade.sql
    then task_management.sql

PUT THE WEBSITE ONLINE (free)
  Netlify: connect this GitHub repository (or drag this folder onto app.netlify.com/drop).
  In Supabase > Authentication > URL Configuration, set Site URL and Redirect URLs to your Netlify address.

WINDOWS DESKTOP APP (optional)
  npm install
  npm run dist          -> installer in dist/
