-- The CRM nudge triggers (added outside this repo as `crm_nudge_on_payment`) had no
-- demo-reset guard, so _demo_restore() refused to run and the superadmin could not open
-- the demo. Same triggers, now skipped while the demo is being reset.

DROP TRIGGER IF EXISTS crm_nudge_payment ON public.subscription_payments;
CREATE TRIGGER crm_nudge_payment
  AFTER INSERT OR UPDATE OF status, paid_at, amount_kes ON public.subscription_payments
  FOR EACH ROW WHEN (current_setting('ams.demo_restore', true) IS DISTINCT FROM 'on')
  EXECUTE FUNCTION public.crm_nudge('ams');

DROP TRIGGER IF EXISTS crm_nudge_extension ON public.agencies;
CREATE TRIGGER crm_nudge_extension
  AFTER UPDATE OF paid_until ON public.agencies
  FOR EACH ROW WHEN (current_setting('ams.demo_restore', true) IS DISTINCT FROM 'on'
                     AND new.paid_until IS NOT NULL
                     AND new.paid_until > COALESCE(old.paid_until, '-infinity'::date))
  EXECUTE FUNCTION public.crm_nudge('ams');
