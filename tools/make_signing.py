"""One-time Apple setup for the Baseline iPhone app (formerly Macro Polo), run on Bill's PC. Safe to run again.

  1. Registers the app ID com.billroth.macropolo (with HealthKit) and the recording add-on's
     com.billroth.macropolo.broadcast. The keychain group they share needs no extra setup.
  2. Reuses the "Apple Distribution" certificate already made for Thumbprint (%USERPROFILE%/.keys).
  3. Makes a fresh App Store provisioning profile for each, tied to that certificate.
  4. Stores everything the TestFlight workflow needs as secrets on this GitHub repo.
  5. Says whether the App Store Connect app record exists yet (Apple only lets a person create that).

Needs: PyJWT, cryptography, gh logged in. Run from the repo folder:  py tools/make_signing.py
Nothing secret is printed.
"""
import base64, json, pathlib, subprocess, sys, time, urllib.error, urllib.parse, urllib.request

import jwt
from cryptography.hazmat.primitives.serialization import pkcs12
from cryptography.x509.oid import NameOID

KEY_ID, ISSUER = "3RBBVQKRVG", "c9053e4a-c97c-4493-bd43-52803492be88"
KEYS = pathlib.Path.home() / ".keys"
API = "https://api.appstoreconnect.apple.com/v1"
APP_ID = "com.billroth.macropolo"
# (app ID, name, profile name, GitHub secret, capabilities)
TARGETS = [(APP_ID, "Baseline", "Macro Polo App Store", "IOS_PROFILE_APP_B64", ["HEALTHKIT"]),
           (APP_ID + ".broadcast", "Baseline Broadcast", "Baseline Broadcast App Store", "IOS_PROFILE_BROADCAST_B64", [])]
P12 = KEYS / "thumbprint-distribution.p12"
P12_PW = KEYS / "thumbprint-distribution.password.txt"
P8 = KEYS / f"AuthKey_{KEY_ID}.p8"
api_key = P8.read_text()


def call(method, path, body=None):
    token = jwt.encode({"iss": ISSUER, "iat": int(time.time()), "exp": int(time.time()) + 900, "aud": "appstoreconnect-v1"},
                       api_key, algorithm="ES256", headers={"kid": KEY_ID, "typ": "JWT"})
    req = urllib.request.Request(API + path, method=method, data=json.dumps(body).encode() if body else None,
                                 headers={"Authorization": "Bearer " + token, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req) as r:
            return r.status, json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"{}")


def need(status, resp, ok, what):
    if status not in ok:
        sys.exit(f"Couldn't {what} (HTTP {status}): " + "; ".join(e.get("detail", "") for e in resp.get("errors", [])))
    return resp


def gh_secret(name, value: bytes):
    subprocess.run(["gh", "secret", "set", name], input=value, check=True, capture_output=True)
    print(f"stored secret {name}")


# The existing distribution certificate.
pw = P12_PW.read_text().strip().encode()
_, cert, _ = pkcs12.load_key_and_certificates(P12.read_bytes(), pw)
serial = format(cert.serial_number, "X")
team = cert.subject.get_attributes_for_oid(NameOID.ORGANIZATIONAL_UNIT_NAME)[0].value
resp = need(*call("GET", "/certificates?filter[certificateType]=DISTRIBUTION&limit=50"), (200,), "list certificates")
cert_id = next((c["id"] for c in resp["data"] if c["attributes"]["serialNumber"].upper().lstrip("0") == serial.lstrip("0")), None)
if not cert_id:
    sys.exit("The certificate in .keys isn't on the Apple account any more. Renew it with keyboard-app/tools/make_signing.py --renew first.")
print("using the existing distribution certificate")

# App IDs, their capabilities, and a fresh profile for each (so it always includes the current capabilities).
for ident, name, profile, secret, wanted in TARGETS:
    resp = need(*call("GET", f"/bundleIds?filter[identifier]={ident}&limit=20"), (200,), f"look up {ident}")
    found = [d for d in resp["data"] if d["attributes"]["identifier"] == ident]
    if found:
        bid = found[0]["id"]
        print(f"app ID {ident} is registered")
    else:
        bid = need(*call("POST", "/bundleIds", {"data": {"type": "bundleIds", "attributes": {
            "identifier": ident, "name": name, "platform": "IOS"}}}), (201,), f"register {ident}")["data"]["id"]
        print(f"registered app ID {ident}")
    caps = need(*call("GET", f"/bundleIds/{bid}/bundleIdCapabilities"), (200,), f"list {ident}'s capabilities")
    have = {c["attributes"]["capabilityType"] for c in caps["data"]}
    for cap in wanted:
        if cap not in have:
            need(*call("POST", "/bundleIdCapabilities", {"data": {"type": "bundleIdCapabilities", "attributes": {"capabilityType": cap},
                "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": bid}}}}}), (201,), f"turn on {cap} for {ident}")
            print(f"turned on {cap} for {ident}")
    resp = need(*call("GET", f"/profiles?filter[name]={urllib.parse.quote(profile)}&limit=20"), (200,), "list profiles")
    for p in resp["data"]:
        need(*call("DELETE", f"/profiles/{p['id']}"), (204,), f"remove old profile {profile}")
    resp = need(*call("POST", "/profiles", {"data": {"type": "profiles", "attributes": {"name": profile, "profileType": "IOS_APP_STORE"},
        "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": bid}},
                          "certificates": {"data": [{"type": "certificates", "id": cert_id}]}}}}), (201,), f"create profile {profile}")
    print(f"made profile '{profile}'")
    gh_secret(secret, resp["data"]["attributes"]["profileContent"].encode())

# Shared secrets for this repo.
gh_secret("IOS_DIST_P12_B64", base64.b64encode(P12.read_bytes()))
gh_secret("IOS_DIST_P12_PASSWORD", pw)
gh_secret("APPLE_TEAM_ID", team.encode())
gh_secret("ASC_KEY_ID", KEY_ID.encode())
gh_secret("ASC_ISSUER_ID", ISSUER.encode())
gh_secret("ASC_KEY_P8_BASE64", base64.b64encode(P8.read_bytes()))

# The app record.
status, resp = call("GET", f"/apps?filter[bundleId]={APP_ID}")
if any(a["attributes"]["bundleId"] == APP_ID for a in resp.get("data", [])):
    print("App Store Connect app record found. Ready for: gh workflow run testflight.yml")
else:
    print(f"No App Store Connect app record yet. On appstoreconnect.apple.com: Apps, +, New App. Platform iOS, "
          f"name Baseline (or any available name), language English (U.S.), bundle ID {APP_ID}, SKU macropolo, Full Access.")
