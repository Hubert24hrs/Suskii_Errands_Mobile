import { assertEquals } from "@std/assert";
import { slimSubscriptions } from "./client.ts";

Deno.test("slimSubscriptions keeps the entitlement lookup keys and drops everything else", () => {
  const [slim] = slimSubscriptions([{
    gives_access: true,
    status: "active",
    store: "test_store",
    product_id: "prod1",
    environment: "sandbox",
    auto_renewal_status: "will_renew",
    current_period_ends_at: 1796525504709,
    total_revenue_in_usd: { gross: 5.98 },
    entitlements: {
      object: "list",
      items: [{ object: "entitlement", id: "entl1", lookup_key: "gold" }, { lookup_key: "Bad Key!" }],
    },
  }]);
  assertEquals(slim.entitlements, ["gold"]);
  assertEquals("total_revenue_in_usd" in slim, false);
});

Deno.test("slimSubscriptions gives an empty list when RevenueCat sends no entitlements", () => {
  assertEquals(slimSubscriptions([{ gives_access: true }])[0].entitlements, []);
});
