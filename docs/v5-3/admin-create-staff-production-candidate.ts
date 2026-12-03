import { createClient } from "npm:@supabase/supabase-js@2";

const PRODUCTION_ORIGIN = "https://homelywood.app";
const corsHeaders = (_origin: string) => ({
  "Access-Control-Allow-Origin": PRODUCTION_ORIGIN,
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
});
const AREAS = ["management", "kitchen", "cash", "waiter", "delivery", "community", "bar"];
const OPERATIONS: Record<string, string[]> = {
  management: ["view_dashboard", "manage_staff", "manage_settings", "view_reports"],
  kitchen: ["view_orders", "acknowledge_orders", "update_order_status", "manage_stock"],
  cash: ["view_orders", "register_payment", "issue_refund", "close_cash"],
  waiter: ["view_tables", "create_order", "edit_order", "cancel_order", "manage_reservations"],
  delivery: ["view_deliveries", "assign_delivery", "update_delivery_status"],
  community: ["view_customers", "manage_customer_profiles", "manage_promotions"],
  bar: ["view_orders", "update_order_status", "create_counter_sale"],
};
const json = (body: unknown, status = 200, origin = "") =>
  new Response(JSON.stringify(body), { status, headers: { ...corsHeaders(origin), "Content-Type": "application/json" } });

Deno.serve(async (req: Request) => {
  const origin = req.headers.get("origin") || "";
  if (origin && origin !== PRODUCTION_ORIGIN) return json({ error: "production_origin_only" }, 403, origin);
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders(origin) });
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405, origin);

  try {
    const url = Deno.env.get("SUPABASE_URL")!;
    if (new URL(url).hostname !== "osilbdyogneeeaeaudns.supabase.co") return json({ error: "production_project_only" }, 503, origin);
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY") || Deno.env.get("SUPABASE_PUBLISHABLE_KEY")!;
    const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
    const authHeader = req.headers.get("Authorization") || "";
    const token = authHeader.replace(/^Bearer\s+/i, "");
    if (!token || token === authHeader) return json({ error: "missing_auth" }, 401, origin);

    const caller = createClient(url, anonKey, {
      global: { headers: { Authorization: `Bearer ${token}` } },
      auth: { persistSession: false },
    });
    const { data: { user: adminUser }, error: authError } = await caller.auth.getUser(token);
    if (authError || !adminUser) return json({ error: "invalid_session" }, 401, origin);
    const { data: isAdmin, error: adminError } = await caller.rpc("is_homelywood_admin");
    if (adminError || !isAdmin) return json({ error: "admin_only" }, 403, origin);

    const body = await req.json();
    const email = String(body.email || "").trim().toLowerCase();
    const fullName = String(body.full_name || "").trim();
    const role = String(body.role || "");
    // Uniform launch profile, enforced on the server for every new waiter.
    const waiterOps = { waiter: ["view_tables", "create_order", "edit_order"], cash: ["view_orders", "register_payment", "close_cash"], kitchen: ["view_orders"], bar: ["view_orders", "update_order_status", "create_counter_sale"] };
    const selectedAreas = role === "waiter" ? Object.keys(waiterOps) : Array.isArray(body.areas) ? body.areas.filter((x: string) => AREAS.includes(x)) : [];
    const requestedOps: Record<string, string[]> = role === "waiter" ? waiterOps : body.operations && typeof body.operations === "object" ? body.operations : {};
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) return json({ error: "email_invalid" }, 400, origin);
    if (fullName.length < 2 || fullName.length > 100) return json({ error: "name_invalid" }, 400, origin);
    if (!["waiter", "cashier", "kitchen", "delivery", "manager"].includes(role)) return json({ error: "role_invalid" }, 400, origin);
    if (!selectedAreas.length) return json({ error: "select_at_least_one_area" }, 400, origin);

    const service = createClient(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
    const { data: invited, error: inviteError } = await service.auth.admin.inviteUserByEmail(email, {
      data: { full_name: fullName, role, account_type: "staff" },
      redirectTo: PRODUCTION_ORIGIN + "/account.html",
    });
    if (inviteError || !invited.user) return json({ error: inviteError?.message || "invite_failed" }, 400, origin);

    const userId = invited.user.id;
    const parts = fullName.split(/\s+/);
    const { error: profileError } = await service.from("profiles").upsert({
      id: userId, full_name: fullName, first_name: parts[0], last_name: parts.slice(1).join(" "),
      role, active: false, is_manager: false, is_admin: false, updated_at: new Date().toISOString(),
    }, { onConflict: "id" });
    if (profileError) throw profileError;

    const areaRows = AREAS.map(area => ({
      user_id: userId, area_key: area, can_access: selectedAreas.includes(area),
      granted_by: adminUser.id, updated_at: new Date().toISOString(),
    }));
    const { error: areaError } = await service.from("staff_area_permissions").upsert(areaRows, { onConflict: "user_id,area_key" });
    if (areaError) throw areaError;

    const operationRows = AREAS.flatMap(area => OPERATIONS[area].map(operation => ({
      user_id: userId, area_key: area, operation_key: operation,
      can_execute: selectedAreas.includes(area) && Array.isArray(requestedOps[area]) && requestedOps[area].includes(operation),
      granted_by: adminUser.id, updated_at: new Date().toISOString(),
    })));
    const { error: operationError } = await service.from("staff_operation_permissions").upsert(operationRows, { onConflict: "user_id,area_key,operation_key" });
    if (operationError) throw operationError;

    const { error: activateError } = await service.from("profiles").update({active:true,updated_at:new Date().toISOString()}).eq("id",userId);
    if (activateError) throw activateError;

    await service.from("staff_activity_logs").insert({
      actor_id: adminUser.id, target_user_id: userId, action: "staff_account_created",
      area_key: "management", description: `Creato account staff ${email} con ruolo ${role}; aree: ${selectedAreas.join(", ")}`,
      device_info: body.device_info || {},
    });
    return json({ success: true, user_id: userId, email, invited: true }, 200, origin);
  } catch (error) {
    console.error("admin-create-staff:", error);
    return json({ error: error instanceof Error ? error.message : "internal_error" }, 500, origin);
  }
});