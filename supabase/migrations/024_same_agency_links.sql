-- 024: rows written straight through the API may only link to records of the same agency.
--
-- The write policies on policies, commission_transactions and renewal_reminders checked the
-- row's own agency_id but not the agency of the records it points at (client, insurer,
-- product line, agent, policy). An Owner/Manager who knew another agency's record ids could
-- link to them. The RPCs already check this; these policies now do too.

-- True when every non-null id belongs to the caller's agency. SECURITY DEFINER so the lookup
-- is not filtered by RLS (an agent cannot see every product line row, for example).
CREATE OR REPLACE FUNCTION public._policy_refs_in_agency(
  p_client_id UUID, p_insurer_id UUID, p_product_line_id UUID, p_agent_id UUID
) RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT (p_client_id IS NULL OR EXISTS (SELECT 1 FROM clients WHERE id = p_client_id AND agency_id = current_user_agency_id()))
     AND (p_insurer_id IS NULL OR EXISTS (SELECT 1 FROM insurers WHERE id = p_insurer_id AND agency_id = current_user_agency_id()))
     AND (p_product_line_id IS NULL OR EXISTS (SELECT 1 FROM product_lines WHERE id = p_product_line_id AND agency_id = current_user_agency_id()))
     AND (p_agent_id IS NULL OR EXISTS (SELECT 1 FROM users WHERE id = p_agent_id AND agency_id = current_user_agency_id()));
$$;

CREATE OR REPLACE FUNCTION public._policy_in_agency(p_policy_id UUID) RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT p_policy_id IS NULL
      OR EXISTS (SELECT 1 FROM policies WHERE id = p_policy_id AND agency_id = current_user_agency_id());
$$;

REVOKE ALL ON FUNCTION public._policy_refs_in_agency(UUID, UUID, UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public._policy_in_agency(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._policy_refs_in_agency(UUID, UUID, UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public._policy_in_agency(UUID) TO authenticated;

-- policies ------------------------------------------------------------------------------
ALTER POLICY policies_manage ON public.policies
  WITH CHECK (
    agency_id = current_user_agency_id() AND is_owner_or_manager()
    AND _policy_refs_in_agency(client_id, insurer_id, product_line_id, agent_id)
  );

ALTER POLICY policies_agent_insert ON public.policies
  WITH CHECK (
    agency_id = current_user_agency_id() AND agent_id = auth.uid()
    AND client_id IN (SELECT clients.id FROM clients WHERE clients.assigned_agent_id = auth.uid())
    AND _policy_refs_in_agency(client_id, insurer_id, product_line_id, agent_id)
  );

ALTER POLICY policies_agent_update ON public.policies
  WITH CHECK (
    agency_id = current_user_agency_id() AND agent_id = auth.uid()
    AND client_id IN (SELECT clients.id FROM clients WHERE clients.assigned_agent_id = auth.uid())
    AND _policy_refs_in_agency(client_id, insurer_id, product_line_id, agent_id)
  );

-- commission_transactions ---------------------------------------------------------------
ALTER POLICY commission_tx_manage ON public.commission_transactions
  WITH CHECK (
    agency_id = current_user_agency_id() AND is_owner_or_manager()
    AND _policy_in_agency(policy_id)
  );

-- renewal_reminders ---------------------------------------------------------------------
ALTER POLICY renewal_reminders_manage ON public.renewal_reminders
  WITH CHECK (
    agency_id = current_user_agency_id() AND is_owner_or_manager()
    AND _policy_in_agency(policy_id)
  );
