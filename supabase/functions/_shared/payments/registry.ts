import { deploymentEnvironment } from "../environment.ts";
import { FlutterwavePaymentProvider } from "./flutterwave.ts";
import { ConsolePaymentProvider, type PaymentProvider } from "./provider.ts";

/**
 * The providers this deployment can use, built from its environment. Flutterwave is registered
 * only when its secret key is set, so an environment without one still routes to nothing rather
 * than to a half-configured adapter. A live key outside production is refused, and so is a test
 * key inside it: the brief forbids live mode without explicit authorisation, and a test key in
 * production would tell a customer they had paid when nobody had.
 */
export function providersFromEnv(env: (name: string) => string | undefined): Map<string, PaymentProvider> {
  const environment = deploymentEnvironment(env("SUSKII_ENV"));
  const providers = new Map<string, PaymentProvider>([
    ["console", new ConsolePaymentProvider(environment, env("CONSOLE_WEBHOOK_SECRET") ?? "")],
  ]);

  const secretKey = env("FLW_SECRET_KEY");
  if (secretKey) {
    const isTest = secretKey.startsWith("FLWSECK_TEST");
    const liveAllowed = env("FLW_ALLOW_LIVE") === "true";
    if (!isTest && !liveAllowed) throw new Error("FLW_SECRET_KEY is a live key and FLW_ALLOW_LIVE is not set");
    if (isTest && environment === "production" && env("FLW_ALLOW_TEST_IN_PRODUCTION") !== "true") {
      throw new Error("FLW_SECRET_KEY is a test key in production");
    }
    const site = env("PUBLIC_SITE_URL") ?? "https://suskiierrand.com";
    providers.set(
      "flutterwave",
      new FlutterwavePaymentProvider({
        secretKey,
        secretHash: env("FLW_SECRET_HASH") ?? "",
        defaultRedirectUrl: env("FLW_REDIRECT_URL") ?? `${site.replace(/\/$/, "")}/pay/return`,
        logoUrl: env("FLW_LOGO_URL"),
        relay: env("FLW_RELAY_URL") && env("FLW_RELAY_SECRET")
          ? { url: env("FLW_RELAY_URL")!, secret: env("FLW_RELAY_SECRET")! }
          : undefined,
      }),
    );
  }
  return providers;
}
