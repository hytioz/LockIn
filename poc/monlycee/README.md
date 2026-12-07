# Monlycee.net / PRONOTE PoC

This local check tries the Ile-de-France ENT connector, reads homework due from today onward, and looks for at least one lesson within the next 14 days. It does not save credentials or school data.

In PowerShell, from this folder:

```powershell
py -m venv .venv
.venv\Scripts\Activate.ps1
python -m pip install -r requirements.txt
python test_auth.py
```

The script asks for the direct PRONOTE URL for your school (usually ending in `eleve.html`), your username, and your password. Use the URL of the PRONOTE page reached through the ENT, not the ENT home page. The password is entered without being displayed. Do not send it here. Share only the status lines and homework/lesson counts; do not include personal details or school data.

Continue with the integration only if the script prints `POC PASS`.
