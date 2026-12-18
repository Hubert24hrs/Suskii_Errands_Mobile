export type DeploymentEnvironment = "development" | "staging" | "production";

/**
 * What kind of deployment this is, from `SUSKII_ENV`. Fails closed: only the exact strings
 * `development` and `staging` relax anything, so a missing, misspelt or differently named value
 * (Terraform's `prod`, say) behaves as production — the console payment, SMS and notification
 * providers refuse to run there, and a Flutterwave test key is refused.
 */
export function deploymentEnvironment(value: string | undefined): DeploymentEnvironment {
  return value === "development" || value === "staging" ? value : "production";
}
