// Apple App Attest: proof that a request comes from the genuine Agent One app on a real iPhone.
// https://developer.apple.com/documentation/devicecheck/validating-apps-that-connect-to-your-server
import "reflect-metadata";
import * as x509 from "@peculiar/x509";

x509.cryptoProvider.set(crypto);

const APPLE_ROOT = `-----BEGIN CERTIFICATE-----
MIICITCCAaegAwIBAgIQC/O+DvHN0uD7jG5yH2IXmDAKBggqhkjOPQQDAzBSMSYw
JAYDVQQDDB1BcHBsZSBBcHAgQXR0ZXN0YXRpb24gUm9vdCBDQTETMBEGA1UECgwK
QXBwbGUgSW5jLjETMBEGA1UECAwKQ2FsaWZvcm5pYTAeFw0yMDAzMTgxODMyNTNa
Fw00NTAzMTUwMDAwMDBaMFIxJjAkBgNVBAMMHUFwcGxlIEFwcCBBdHRlc3RhdGlv
biBSb290IENBMRMwEQYDVQQKDApBcHBsZSBJbmMuMRMwEQYDVQQIDApDYWxpZm9y
bmlhMHYwEAYHKoZIzj0CAQYFK4EEACIDYgAERTHhmLW07ATaFQIEVwTtT4dyctdh
NbJhFs/Ii2FdCgAHGbpphY3+d8qjuDngIN3WVhQUBHAoMeQ/cLiP1sOUtgjqK9au
Yen1mMEvRq9Sk3Jm5X8U62H+xTD3FE9TgS41o0IwQDAPBgNVHRMBAf8EBTADAQH/
MB0GA1UdDgQWBBSskRBTM72+aEH/pwyp5frq5eWKoTAOBgNVHQ8BAf8EBAMCAQYw
CgYIKoZIzj0EAwMDaAAwZQIwQgFGnByvsiVbpTKwSga0kP0e8EeDS4+sQmTvb7vn
53O5+FRXgeLhpJ06ysC5PrOyAjEAp5U4xDgEgllF7En3VcE3iexZZtKeYnpqtijV
oyFraWVIyd/dganmrduC1bmTBGwD
-----END CERTIFICATE-----`;

const NONCE_OID = "1.2.840.113635.100.8.2";

export const sha256 = async (bytes) => new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
export const fromBase64 = (s) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
export const toBase64 = (b) => btoa(String.fromCharCode(...b));

const concat = (a, b) => {
  const out = new Uint8Array(a.length + b.length);
  out.set(a);
  out.set(b, a.length);
  return out;
};
const same = (a, b) => a.length === b.length && a.every((x, i) => x === b[i]);

/// The subset of CBOR that attestations and assertions use: maps, arrays, strings, byte strings, integers.
function cbor(bytes) {
  let at = 0;
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const length = (info) => {
    if (info < 24) return info;
    if (info === 24) return bytes[at++];
    if (info === 25) { at += 2; return view.getUint16(at - 2); }
    if (info === 26) { at += 4; return view.getUint32(at - 4); }
    throw new Error("unsupported CBOR length");
  };
  const item = () => {
    const head = bytes[at++];
    const n = length(head & 31);
    switch (head >> 5) {
      case 0: return n;
      case 2: at += n; return bytes.slice(at - n, at);
      case 3: at += n; return new TextDecoder().decode(bytes.slice(at - n, at));
      case 4: return Array.from({ length: n }, item);
      case 5: { const map = {}; for (let i = 0; i < n; i++) { const key = item(); map[key] = item(); } return map; }
      default: throw new Error("unsupported CBOR type");
    }
  };
  return item();
}

function authenticatorData(d) {
  const view = new DataView(d.buffer, d.byteOffset, d.byteLength);
  const data = { rpIdHash: d.slice(0, 32), counter: view.getUint32(33) };
  if (d.length > 55) {
    data.aaguid = d.slice(37, 53);
    data.credentialId = d.slice(55, 55 + view.getUint16(53));
  }
  return data;
}

/// Checks a new key's attestation and returns its public key (SPKI, base64) to keep for later assertions.
export async function verifyAttestation({ keyId, attestation, challenge, appId, production }) {
  const { fmt, attStmt, authData } = cbor(attestation);
  if (fmt !== "apple-appattest") throw new Error("not an App Attest attestation");

  // 1. The certificates chain up to Apple's App Attestation root.
  const [leaf, intermediate] = attStmt.x5c.map((der) => new x509.X509Certificate(der));
  const root = new x509.X509Certificate(APPLE_ROOT);
  const date = new Date();
  if (!(await leaf.verify({ publicKey: intermediate, date })) || !(await intermediate.verify({ publicKey: root, date })))
    throw new Error("certificate chain is not Apple's");

  // 2. The certificate's nonce covers this authenticator data and our one-time challenge.
  const nonce = await sha256(concat(authData, await sha256(challenge)));
  const extension = leaf.getExtension(NONCE_OID);
  if (!extension || !same(new Uint8Array(extension.value).slice(-32), nonce)) throw new Error("nonce mismatch");

  // 3. The key id is the hash of the certified public key.
  const spki = new Uint8Array(leaf.publicKey.rawData);
  if (!same(await sha256(spki.slice(-65)), fromBase64(keyId))) throw new Error("key id mismatch");

  // 4. The key belongs to our app, is new, and comes from the expected App Attest environment.
  const data = authenticatorData(authData);
  if (!same(data.rpIdHash, await sha256(new TextEncoder().encode(appId)))) throw new Error("wrong app");
  if (data.counter !== 0) throw new Error("key already used");
  const aaguid = new TextDecoder().decode(data.aaguid).replace(/\0+$/, "");
  if (aaguid !== (production ? "appattest" : "appattestdevelop")) throw new Error(`wrong App Attest environment: ${aaguid}`);
  if (!same(data.credentialId, fromBase64(keyId))) throw new Error("credential id mismatch");

  return toBase64(spki);
}

/// ECDSA signatures arrive DER-encoded; WebCrypto wants r and s, 32 bytes each.
function rawSignature(der) {
  let at = 2;
  const part = () => {
    const n = der[at + 1];
    let value = der.slice(at + 2, at + 2 + n);
    at += 2 + n;
    while (value.length > 32 && value[0] === 0) value = value.slice(1);
    const out = new Uint8Array(32);
    out.set(value, 32 - value.length);
    return out;
  };
  return concat(part(), part());
}

/// Checks an assertion over a request (its body's hash) and returns the key's new counter.
export async function verifyAssertion({ assertion, clientDataHash, publicKey, appId, lastCounter }) {
  const { signature, authenticatorData: authData } = cbor(assertion);
  const key = await crypto.subtle.importKey("spki", fromBase64(publicKey), { name: "ECDSA", namedCurve: "P-256" }, false, ["verify"]);
  const nonce = await sha256(concat(authData, clientDataHash));
  if (!(await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, key, rawSignature(signature), nonce)))
    throw new Error("bad signature");
  const data = authenticatorData(authData);
  if (!same(data.rpIdHash, await sha256(new TextEncoder().encode(appId)))) throw new Error("wrong app");
  if (data.counter <= lastCounter) throw new Error("replayed request");
  return data.counter;
}
