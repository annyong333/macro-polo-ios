# Apple setup (one time)

This reuses the App Store Connect API key and the distribution certificate made for Thumbprint
(both in `%USERPROFILE%\.keys`). Only the app record needs a person.

1. **Run the signing script** from this folder: `py tools/make_signing.py`
   It registers the app ID `com.billroth.macropolo` with HealthKit, makes the "Macro Polo App Store"
   provisioning profile, and stores all the secrets the TestFlight workflow needs on this GitHub repo.
2. **Create the app record** (Apple doesn't allow this by API). On appstoreconnect.apple.com: Apps, **+**, New App.
   - Platform iOS, name "Macro Polo" (or any available name), language English (U.S.)
   - Bundle ID `com.billroth.macropolo`, SKU `macropolo`, User Access: Full Access
3. **Build and upload:** `gh workflow run testflight.yml`. After Apple finishes processing (10 to 30 minutes),
   add the build to a TestFlight internal group with you in it, and install from the TestFlight app.

The certificate and profile last a year. When the certificate is renewed for Thumbprint, run step 1 again here.
