// Only trust the configured Access tenant, never a key URL supplied by a client.
const tenant = /^https:\/\/[a-z0-9-]+\.cloudflareaccess\.com$/;
const audience =
  "4ea6bce0ada252b1f94b2b74031fbd7dadd1f8eb1c220d1877e4d6c606215c6a";
const bytes = (part) =>
  Uint8Array.from(atob(part.replaceAll("-", "+").replaceAll("_", "/")), (c) =>
    c.charCodeAt(0),
  );
const decode = (part) => JSON.parse(new TextDecoder().decode(bytes(part)));
const algorithm = { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" };
let cached;
async function keys(issuer) {
  if (!cached || cached.until < Date.now()) {
    const r = await fetch(issuer + "/cdn-cgi/access/certs", {
      redirect: "manual",
      signal: AbortSignal.timeout(5000),
    });
    if (!r.ok) throw new Error("Access key lookup failed");
    cached = { keys: (await r.json()).keys, until: Date.now() + 300000 };
  }
  return cached.keys;
}
export async function authorized(
  request,
  { OWNER: owner, ACCESS_ISSUER: issuer },
) {
  try {
    if (!tenant.test(issuer)) return false;
    const token = request.headers.get("Cf-Access-Jwt-Assertion");
    if (!owner || !token || token.length > 16384) return false;
    const parts = token.split(".");
    if (parts.length !== 3) return false;
    const [head, body, sig] = parts;
    const { alg, kid } = decode(head);
    const claims = decode(body),
      now = Date.now() / 1000;
    if (
      alg !== "RS256" ||
      !kid ||
      claims.iss !== issuer ||
      claims.type !== "app" ||
      !Array.isArray(claims.aud) ||
      !claims.aud.includes(audience) ||
      !Number.isFinite(claims.exp) ||
      claims.exp <= now ||
      claims.nbf > now ||
      claims.iat > now + 30 ||
      !claims.sub ||
      claims.email?.toLowerCase() !== owner.toLowerCase()
    )
      return false;
    const jwk = (await keys(issuer)).find(
      (k) => k.kid === kid && k.kty === "RSA",
    );
    if (!jwk) return false;
    const key = await crypto.subtle.importKey("jwk", jwk, algorithm, false, [
      "verify",
    ]);
    return await crypto.subtle.verify(
      algorithm,
      key,
      bytes(sig),
      new TextEncoder().encode(head + "." + body),
    );
  } catch {
    return false;
  }
}
