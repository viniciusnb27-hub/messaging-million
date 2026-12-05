export function isMfaRequiredForLogin(env = process.env) {
  const value = String(env.CENTRAL_REQUIRE_MFA || "").trim().toLowerCase();
  return ["1", "true", "yes", "on", "enabled"].includes(value);
}
