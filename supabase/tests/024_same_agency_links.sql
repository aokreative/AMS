-- ============================================================
-- Test 024: rows written through the API cannot link to another
-- agency's records (policies, commission_transactions,
-- renewal_reminders). Rolled back; prints ALL PASSED.
-- ============================================================

BEGIN;

DO $$
DECLARE
  agA UUID := gen_random_uuid();  agB UUID := gen_random_uuid();
  oA  UUID := gen_random_uuid();  aA  UUID := gen_random_uuid();  oB UUID := gen_random_uuid();
  insA UUID; plA UUID; insB UUID; plB UUID;
  cA  UUID := gen_random_uuid();  cAa UUID := gen_random_uuid();  cB UUID := gen_random_uuid();
  pA  UUID := gen_random_uuid();  pB  UUID := gen_random_uuid();
  ctA UUID;
  blocked BOOLEAN;
BEGIN
  INSERT INTO auth.users (id, email, aud, role, instance_id) VALUES
    (oA, 'oa-024@test.local', 'authenticated', 'authenticated', '00000000-0000-0000-0000-000000000000'),
    (aA, 'aa-024@test.local', 'authenticated', 'authenticated', '00000000-0000-0000-0000-000000000000'),
    (oB, 'ob-024@test.local', 'authenticated', 'authenticated', '00000000-0000-0000-0000-000000000000');
  INSERT INTO agencies (id, name) VALUES (agA, 'Agency A 024'), (agB, 'Agency B 024');
  UPDATE agencies SET complimentary_until = DATE '2099-12-31' WHERE id IN (agA, agB);
  INSERT INTO users (id, agency_id, role, full_name, email) VALUES
    (oA, agA, 'owner', 'Owner A', 'oa-024@test.local'),
    (aA, agA, 'agent', 'Agent A', 'aa-024@test.local'),
    (oB, agB, 'owner', 'Owner B', 'ob-024@test.local');
  INSERT INTO insurers (agency_id, name) VALUES (agA, 'Ins A') RETURNING id INTO insA;
  INSERT INTO insurers (agency_id, name) VALUES (agB, 'Ins B') RETURNING id INTO insB;
  INSERT INTO product_lines (agency_id, name) VALUES (agA, 'Motor A') RETURNING id INTO plA;
  INSERT INTO product_lines (agency_id, name) VALUES (agB, 'Motor B') RETURNING id INTO plB;
  INSERT INTO clients (id, agency_id, type, name, assigned_agent_id) VALUES
    (cA, agA, 'individual', 'Client A', oA),
    (cAa, agA, 'individual', 'Client A agent', aA),
    (cB, agB, 'individual', 'Client B', oB);
  INSERT INTO policies (id, agency_id, client_id, insurer_id, product_line_id, agent_id,
                        policy_number, premium_amount, commission_rate, start_date, expiry_date, status) VALUES
    (pA, agA, cA, insA, plA, oA, 'T024-A', 10000, 10, CURRENT_DATE, CURRENT_DATE + 200, 'active'),
    (pB, agB, cB, insB, plB, oB, 'T024-B', 10000, 10, CURRENT_DATE, CURRENT_DATE + 200, 'active');
  INSERT INTO commission_transactions (policy_id, agency_id, amount, expected_date, status)
    VALUES (pA, agA, 1000, CURRENT_DATE + 30, 'pending') RETURNING id INTO ctA;

  -- ---------------- Owner of A ----------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', oA, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;

  -- (a) policy pointing at B's client / insurer / product line / owner: each refused
  blocked := false;
  BEGIN
    INSERT INTO policies (agency_id, client_id, insurer_id, product_line_id, agent_id, policy_number, premium_amount, commission_rate, start_date, expiry_date, status)
    VALUES (agA, cB, insA, plA, oA, 'X1', 1, 10, CURRENT_DATE, CURRENT_DATE + 1, 'active');
  EXCEPTION WHEN insufficient_privilege THEN blocked := true; END;
  ASSERT blocked, '(a) policy with another agency''s client was allowed';

  blocked := false;
  BEGIN
    INSERT INTO policies (agency_id, client_id, insurer_id, product_line_id, agent_id, policy_number, premium_amount, commission_rate, start_date, expiry_date, status)
    VALUES (agA, cA, insB, plA, oA, 'X2', 1, 10, CURRENT_DATE, CURRENT_DATE + 1, 'active');
  EXCEPTION WHEN insufficient_privilege THEN blocked := true; END;
  ASSERT blocked, '(a) policy with another agency''s insurer was allowed';

  blocked := false;
  BEGIN
    INSERT INTO policies (agency_id, client_id, insurer_id, product_line_id, agent_id, policy_number, premium_amount, commission_rate, start_date, expiry_date, status)
    VALUES (agA, cA, insA, plB, oA, 'X3', 1, 10, CURRENT_DATE, CURRENT_DATE + 1, 'active');
  EXCEPTION WHEN insufficient_privilege THEN blocked := true; END;
  ASSERT blocked, '(a) policy with another agency''s product line was allowed';

  blocked := false;
  BEGIN
    INSERT INTO policies (agency_id, client_id, insurer_id, product_line_id, agent_id, policy_number, premium_amount, commission_rate, start_date, expiry_date, status)
    VALUES (agA, cA, insA, plA, oB, 'X4', 1, 10, CURRENT_DATE, CURRENT_DATE + 1, 'active');
  EXCEPTION WHEN insufficient_privilege THEN blocked := true; END;
  ASSERT blocked, '(a) policy with another agency''s agent was allowed';

  -- (b) moving an existing policy onto B's client is refused
  blocked := false;
  BEGIN
    UPDATE policies SET client_id = cB WHERE id = pA;
  EXCEPTION WHEN insufficient_privilege THEN blocked := true; END;
  ASSERT blocked, '(b) moving a policy to another agency''s client was allowed';

  -- (c) all-own policy still works
  INSERT INTO policies (agency_id, client_id, insurer_id, product_line_id, agent_id, policy_number, premium_amount, commission_rate, start_date, expiry_date, status)
  VALUES (agA, cA, insA, plA, oA, 'OK1', 1, 10, CURRENT_DATE, CURRENT_DATE + 1, 'active');

  -- (d) commission line re-pointed at B's policy is refused; own still fine
  blocked := false;
  BEGIN
    UPDATE commission_transactions SET policy_id = pB WHERE id = ctA;
  EXCEPTION WHEN insufficient_privilege THEN blocked := true; END;
  ASSERT blocked, '(d) commission line moved to another agency''s policy';
  blocked := false;
  BEGIN
    INSERT INTO commission_transactions (policy_id, agency_id, amount, expected_date, status)
    VALUES (pB, agA, 1, CURRENT_DATE, 'pending');
  EXCEPTION WHEN insufficient_privilege THEN blocked := true; END;
  ASSERT blocked, '(d) commission line created on another agency''s policy';
  INSERT INTO commission_transactions (policy_id, agency_id, amount, expected_date, status)
  VALUES (pA, agA, 1, CURRENT_DATE, 'pending');

  -- (e) renewal reminder on B's policy is refused; own still fine
  blocked := false;
  BEGIN
    INSERT INTO renewal_reminders (policy_id, agency_id, reminder_date, channel) VALUES (pB, agA, CURRENT_DATE, 'sms');
  EXCEPTION WHEN insufficient_privilege THEN blocked := true; END;
  ASSERT blocked, '(e) reminder on another agency''s policy was allowed';
  INSERT INTO renewal_reminders (policy_id, agency_id, reminder_date, channel) VALUES (pA, agA, CURRENT_DATE, 'sms');

  RESET ROLE;

  -- ---------------- Agent of A ----------------
  PERFORM set_config('request.jwt.claims', json_build_object('sub', aA, 'role', 'authenticated')::text, true);
  SET LOCAL ROLE authenticated;

  blocked := false;
  BEGIN
    INSERT INTO policies (agency_id, client_id, insurer_id, product_line_id, agent_id, policy_number, premium_amount, commission_rate, start_date, expiry_date, status)
    VALUES (agA, cAa, insB, plA, aA, 'X5', 1, 10, CURRENT_DATE, CURRENT_DATE + 1, 'active');
  EXCEPTION WHEN insufficient_privilege THEN blocked := true; END;
  ASSERT blocked, '(f) agent policy with another agency''s insurer was allowed';

  INSERT INTO policies (agency_id, client_id, insurer_id, product_line_id, agent_id, policy_number, premium_amount, commission_rate, start_date, expiry_date, status)
  VALUES (agA, cAa, insA, plA, aA, 'OK2', 1, 10, CURRENT_DATE, CURRENT_DATE + 1, 'active');

  RESET ROLE;
END $$;

SELECT 'ALL PASSED' AS result;

ROLLBACK;
