SleepHealth Solutions Portal (Meril)
====================================
One website with two separate sections:
  - Tasks    : task management (assign, accept, progress, submit, review/approve, concerns, comments, notifications)
  - Service  : PAP device service tickets (CPAP / BiPAP / COPD), customer complaint register (CAPA),
               issue library, products, photos, history
Works on desktop and phone, can be installed as a phone app, and sends phone notifications.
Tasks can be given to one person or to a group (each person gets their own linked copy). Data is stored in Supabase (PostgreSQL) with row-level security.

FILES
  index.html                 the website (single file)
  config.js                  Supabase Project URL + publishable (anon) key. NEVER put the service_role / secret key here.
  SleepHealth_Logo_Color.svg / .png, Meril_Logo_Color.svg   logos
  manifest.webmanifest, sw.js, icon-*.png, apple-touch-icon.png, badge-96.png
                             make the site installable as a phone app and show notifications
  supabase/functions/send-push/index.ts
                             server code that sends phone notifications (Supabase Edge Function)
  main.js, package.json      optional Windows desktop app (Electron)

DATABASE (run in Supabase > SQL Editor, in this order)
  New Supabase project:
    1. database_setup.sql            builds the service-ticket database (edit the FIRST ADMIN line at the end first)
    2. task_management.sql           adds the task-management system and employee hierarchy
  Existing project (already set up before):
    run any upgrade you have not run yet:
      database_audit_upgrade.sql, database_app_ticket_fields_upgrade.sql,
      database_ticket_complaint_upgrade.sql, database_service_ticket_security_upgrade.sql,
      database_complaint_number_upgrade.sql, database_group_tasks_and_push_upgrade.sql
    then task_management.sql

PUT THE WEBSITE ONLINE (free)
  Netlify: connect this GitHub repository (or drag this folder onto app.netlify.com/drop).
  In Supabase > Authentication > URL Configuration, set Site URL and Redirect URLs to your Netlify address.

WINDOWS DESKTOP APP (optional)
  npm install
  npm run dist          -> installer in dist/

PHONE APP AND NOTIFICATIONS
  The site must be opened from its https address (for example your Netlify address).
  Android (Chrome): open the site > Notifications page > Install app > Turn on notifications.
  iPhone (iOS 16.4 or later): open the site in Safari > Share > Add to Home Screen,
    open the app from the home screen > Notifications page > Turn on notifications.
  Use "Send a test" on the Notifications page to check it.
  Signing out turns notifications off for that device.
