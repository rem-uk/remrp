// Supabase connection for remrp (organisation rem, project sales-forecast, schema remrp).
// This is the project's publishable (public) key: safe to publish. On its own it opens nothing: people sign in with an
// emailed link, and the database only answers emails on the access list (rem_forecast.app_user, shared with the forecast app).
window.REMRP_CONFIG = {
  url: 'https://usscqeanqbawfbzufrtp.supabase.co',
  anonKey: 'sb_publishable_euVXXKPk5O5FdWKUGuvJ8w_uKKUIFjY',
  schema: 'remrp',
  label: 'REM database'
};
