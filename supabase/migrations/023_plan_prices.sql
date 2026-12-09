-- 023: custom prices per plan, per agency.
--
-- A superadmin can set a special monthly price on any plan for one agency,
-- ahead of time. The agency sees it (and is charged it) only on that plan;
-- other plans stay at the standard price. A price stays until the superadmin
-- removes it (no longer cleared when the agency changes plan).
--
-- agencies.custom_prices = {"<tier key>": <whole KES above 0>, ...}
-- Replaces agencies.custom_price_kes (which only covered the current plan).

-- 1. Column -----------------------------------------------------------
ALTER TABLE public.agencies
  ADD COLUMN IF NOT EXISTS custom_prices JSONB NOT NULL DEFAULT '{}'::jsonb
  CHECK (jsonb_typeof(custom_prices) = 'object');

UPDATE public.agencies
   SET custom_prices = jsonb_build_object(subscription_tier, custom_price_kes)
 WHERE custom_price_kes IS NOT NULL;

-- Demo reset copies only the columns its saved copy has: give it this one so
-- prices tried out in the demo are thrown away on leaving.
ALTER TABLE demo_snapshot.agencies
  ADD COLUMN IF NOT EXISTS custom_prices JSONB NOT NULL DEFAULT '{}'::jsonb;

-- 2. Prices no longer vanish on a plan change -------------------------
DROP TRIGGER IF EXISTS agencies_clear_custom_price ON public.agencies;
DROP FUNCTION IF EXISTS public._clear_custom_price_on_tier_change();

-- 3. Admin history snapshots ------------------------------------------
CREATE OR REPLACE FUNCTION public._admin_begin(p_agency_id uuid, p_note text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE
  v JSONB;
BEGIN
  PERFORM public._assert_platform_admin();
  IF p_note IS NULL OR btrim(p_note) = '' THEN
    RAISE EXCEPTION 'Add a note';
  END IF;
  SELECT jsonb_build_object(
           'subscription_tier', subscription_tier, 'paid_until', paid_until,
           'complimentary_until', complimentary_until, 'custom_prices', custom_prices,
           'suspended_at', suspended_at, 'suspended_reason', suspended_reason)
    INTO v FROM agencies WHERE id = p_agency_id FOR UPDATE;
  IF v IS NULL THEN
    RAISE EXCEPTION 'Agency not found';
  END IF;
  RETURN v;
END;
$$;

CREATE OR REPLACE FUNCTION public._admin_log(p_agency_id uuid, p_action text, p_before jsonb, p_note text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
BEGIN
  INSERT INTO admin_actions (agency_id, admin_id, action, before, after, note)
  SELECT p_agency_id, auth.uid(), p_action, p_before,
         jsonb_build_object(
           'subscription_tier', subscription_tier, 'paid_until', paid_until,
           'complimentary_until', complimentary_until, 'custom_prices', custom_prices,
           'suspended_at', suspended_at, 'suspended_reason', suspended_reason),
         btrim(p_note)
    FROM agencies WHERE id = p_agency_id;
END;
$$;

-- 4. Agency list: current plan's price + every custom price ----------
CREATE OR REPLACE FUNCTION public._admin_rows()
RETURNS SETOF jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  WITH t AS (SELECT (now() AT TIME ZONE 'Africa/Nairobi')::date AS today)
  SELECT jsonb_build_object(
           'id', a.id,
           'name', a.name,
           'status', CASE
                       WHEN a.suspended_at IS NOT NULL THEN 'suspended'
                       WHEN a.complimentary_until IS NOT NULL AND a.complimentary_until >= t.today THEN 'comped'
                       WHEN a.paid_until IS NOT NULL AND a.paid_until >= t.today THEN 'active'
                       WHEN a.paid_until IS NOT NULL AND a.paid_until + 3 >= t.today THEN 'grace'
                       ELSE 'unpaid'
                     END,
           'tier', a.subscription_tier,
           'price_kes', coalesce((a.custom_prices ->> a.subscription_tier)::int, st.price_kes),
           'custom_prices', a.custom_prices,
           'paid_until', a.paid_until,
           'complimentary_until', a.complimentary_until,
           'suspended_at', a.suspended_at,
           'suspended_reason', a.suspended_reason,
           'currency', a.currency,
           'created_at', a.created_at,
           'members', (SELECT count(*) FROM users u WHERE u.agency_id = a.id AND u.deactivated_at IS NULL),
           'active_policies', (SELECT count(*) FROM policies p WHERE p.agency_id = a.id AND p.status IN ('active', 'pending')),
           'owners', coalesce((SELECT jsonb_agg(jsonb_build_object('full_name', u.full_name, 'email', u.email, 'phone', u.phone) ORDER BY u.created_at)
                                 FROM users u WHERE u.agency_id = a.id AND u.role = 'owner' AND u.deactivated_at IS NULL), '[]'::jsonb),
           'last_paid_at', lp.paid_at,
           'last_paid_kes', lp.amount_kes
         )
    FROM agencies a
    CROSS JOIN t
    LEFT JOIN subscription_tiers st ON st.key = a.subscription_tier
    LEFT JOIN LATERAL (
      SELECT sp.paid_at, sp.amount_kes FROM subscription_payments sp
       WHERE sp.agency_id = a.id AND sp.status = 'paid'
       ORDER BY sp.paid_at DESC NULLS LAST LIMIT 1
    ) lp ON true
   ORDER BY a.created_at DESC;
$$;

-- 5. Set or clear one plan's price -----------------------------------
DROP FUNCTION IF EXISTS public.admin_set_custom_price(uuid, integer, text);

CREATE OR REPLACE FUNCTION public.admin_set_plan_price(p_agency_id uuid, p_tier text, p_price_kes integer, p_note text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE v_before JSONB := public._admin_begin(p_agency_id, p_note);
BEGIN
  IF NOT EXISTS (SELECT 1 FROM subscription_tiers WHERE key = p_tier) THEN RAISE EXCEPTION 'Pick a plan'; END IF;
  IF p_price_kes IS NOT NULL AND p_price_kes <= 0 THEN RAISE EXCEPTION 'Enter a price above 0'; END IF;
  UPDATE agencies
     SET custom_prices = CASE WHEN p_price_kes IS NULL THEN custom_prices - p_tier
                              ELSE custom_prices || jsonb_build_object(p_tier, p_price_kes) END
   WHERE id = p_agency_id;
  PERFORM public._admin_log(p_agency_id, 'set_plan_price', v_before, p_note);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.admin_set_plan_price(uuid, text, integer, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_set_plan_price(uuid, text, integer, text) TO authenticated;

-- 6. CRM export: same shape, price of the current plan ---------------
CREATE OR REPLACE FUNCTION public.crm_export_agencies(p_key text)
RETURNS TABLE(id uuid, name text, tier text, monthly_price numeric, paid_until date, complimentary_until date,
              is_demo boolean, suspended boolean, created_at timestamp with time zone, email text, phone text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public', 'extensions' AS $$
begin
  if p_key is null or encode(extensions.digest(p_key, 'sha256'), 'hex')
       <> 'ac33059a0633f096c8f4cf0f837109cd4c724c4b8f367489a5f562b097ee108a' then
    raise exception 'Unauthorized';
  end if;
  return query
  select a.id, a.name, a.subscription_tier,
         coalesce((a.custom_prices ->> a.subscription_tier)::numeric, t.price_kes::numeric),
         a.paid_until, a.complimentary_until, coalesce(a.is_demo, false), a.suspended_at is not null,
         a.created_at, a.email, a.phone
    from public.agencies a left join public.subscription_tiers t on t.key = a.subscription_tier;
end;
$$;

-- 7. Retire the old single-price column ------------------------------
ALTER TABLE public.agencies DROP COLUMN IF EXISTS custom_price_kes;
