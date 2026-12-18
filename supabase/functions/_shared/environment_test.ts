import { assertEquals } from "@std/assert";
import { deploymentEnvironment } from "./environment.ts";

Deno.test("only the exact development and staging values relax anything", () => {
  assertEquals(deploymentEnvironment("development"), "development");
  assertEquals(deploymentEnvironment("staging"), "staging");
  assertEquals(deploymentEnvironment("production"), "production");
});

Deno.test("anything else, including nothing at all, is production", () => {
  for (const value of [undefined, "", "prod", "dev", "Staging", " staging", "staging ", "test", "sandbox"]) {
    assertEquals(deploymentEnvironment(value), "production", String(value));
  }
});
