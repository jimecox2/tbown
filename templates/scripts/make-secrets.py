#!/usr/bin/env python3
"""make-secrets.py — keys and passwords of this environment, made where it runs.

Reads ../secrets.env (this environment folder), makes every EMPTY password with a strong random value
(the first time only - a value once made is never changed), saves it back, and writes each stack's
.secrets.env (chmod 600) from it. Run it through 03-make-passwords.sh (deploy-all.sh does), and again after you paste a key:

    bash $TB/scripts/03-make-passwords.sh

Passwords are made on the machine that runs this, so with the recommended hand-over they never leave
the server. Never change a database password here after the first deploy: the database keeps the old one.
"""
import os
import re
import secrets
import string
import sys

ENV_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SECRETS = os.path.join(ENV_DIR, "secrets.env")

KEYS = [  # pasted by you; empty = that feature is off
    ("GEMINI_API_KEY", "Google Gemini key, starts with AIza - Ask AI, AI Create, help assistant"),
    ("SMTP_USER", "Brevo SMTP login (SMTP & API -> SMTP), e.g. xxxx@smtp-brevo.com - registration and password emails"),
    ("SMTP_PASS", "Brevo SMTP key (not an API key), with the one above"),
    ("STRAPI_ADMIN_TOKEN", "Strapi API token, Full access - made AFTER Strapi is up (guide: Strapi API token)"),
    ("STRIPE_SECRET_KEY", "only if you sell licences: sk_test_... (not PROD) or sk_live_... (PROD)"),
    ("STRIPE_PUBLISHABLE_KEY", "with the one above: pk_test_... or pk_live_..."),
    # Project alerts (Timebars Cloud, Notification Setup page shows which are set). Empty = that channel is off.
    ("BREVO_API_KEY", "Brevo API key xkeysib-... (SMTP & API -> API Keys; not the SMTP key) - alert texts and emails"),
    ("BREVO_SMS_SENDER", "Brevo SMS sender: your registered toll-free number with country code, e.g. 18005550199"),
    ("NOTIFICATION_EMAIL_FROM", "sender address for alert emails, verified in Brevo, e.g. alerts@yourcompany.com"),
    ("TWILIO_ACCOUNT_SID", "optional, Twilio texts instead of Brevo: Account SID (AC...)"),
    ("TWILIO_AUTH_TOKEN", "with the one above: Twilio Auth Token"),
    ("TWILIO_PHONE_NUMBER", "with the one above: Twilio number, e.g. +14165550199"),
    ("PUSHOVER_APP_TOKEN", "optional, Pushover push alerts: application token from pushover.net"),
    ("PUSHOVER_USER_KEY", "optional default Pushover user key for people with none of their own"),
    ("NOTIFICATION_STRAPI_KEY", "Strapi API token (read) for the scheduled alert run (send-notification.sh)"),
    ("NOTIFICATION_CRON_SECRET", "optional: any long random text; the scheduled alert run (send-notification.sh) sends the same"),
    # User activity logging (tbactivity). Empty = no account list and no account_created events; the rest still works.
    ("STRAPI_READ_TOKEN", "Strapi API token, Custom: Users-permissions User find + findOne only - made AFTER Strapi is up; tbactivity's hourly user list"),
    # Project trends (only with TRENDS=yes). Empty = Timebars Cloud cannot store trend snapshots.
    ("TREND_STRAPI_TOKEN", "trend Strapi (tbtrend-strapi) API token, Full access - made AFTER it is up (DEPLOY.md, Project trends)"),
]
PASSWORDS = ["POSTGRES_PASSWORD", "STRAPI_DB_PASSWORD", "PGADMIN_DEFAULT_PASSWORD", "APP_KEYS", "API_TOKEN_SALT",
             "ADMIN_JWT_SECRET", "TRANSFER_TOKEN_SALT", "JWT_SECRET", "WWW_NEXTAUTH_SECRET", "CLOUD_NEXTAUTH_SECRET",
             "ACTIVITY_DB_PASSWORD", "ACTIVITY_INGEST_KEY", "ACTIVITY_IP_SALT"]
# The blog's own (only made when this environment has a blog: a tbblog folder). Its Strapi 5 never shares tbbe's.
BLOG_PASSWORDS = ["TBBLOG_DB_PASSWORD", "TBBLOG_APP_KEYS", "TBBLOG_API_TOKEN_SALT", "TBBLOG_ADMIN_JWT_SECRET",
                  "TBBLOG_TRANSFER_TOKEN_SALT", "TBBLOG_JWT_SECRET", "TBBLOG_ENCRYPTION_KEY", "TBBLOG_AUTH_SECRET",
                  "TBBLOG_REVALIDATE_SECRET"]
# The trend Strapi's own (only made when this environment has Project trends: a tbtrend folder).
TREND_PASSWORDS = ["TBTREND_DB_PASSWORD", "TBTREND_APP_KEYS", "TBTREND_API_TOKEN_SALT", "TBTREND_ADMIN_JWT_SECRET",
                   "TBTREND_TRANSFER_TOKEN_SALT", "TBTREND_JWT_SECRET", "TBTREND_ENCRYPTION_KEY"]
# What each stack reads: (name in the container, name in secrets.env)
STACKS = {
    "postgres": [("POSTGRES_PASSWORD", "POSTGRES_PASSWORD"), ("STRAPI_DB_PASSWORD", "STRAPI_DB_PASSWORD"),
                 ("PGADMIN_DEFAULT_PASSWORD", "PGADMIN_DEFAULT_PASSWORD")],
    "tbbe": [("DATABASE_PASSWORD", "STRAPI_DB_PASSWORD"), ("APP_KEYS", "APP_KEYS"), ("API_TOKEN_SALT", "API_TOKEN_SALT"),
             ("ADMIN_JWT_SECRET", "ADMIN_JWT_SECRET"), ("TRANSFER_TOKEN_SALT", "TRANSFER_TOKEN_SALT"),
             ("JWT_SECRET", "JWT_SECRET"), ("SMTP_USER", "SMTP_USER"), ("SMTP_PASS", "SMTP_PASS")],
    "tbwww": [("NEXTAUTH_SECRET", "WWW_NEXTAUTH_SECRET"), ("STRAPI_ADMIN_TOKEN", "STRAPI_ADMIN_TOKEN"),
              ("STRIPE_SECRET_KEY", "STRIPE_SECRET_KEY"), ("STRIPE_PUBLISHABLE_KEY", "STRIPE_PUBLISHABLE_KEY"),
              ("ACTIVITY_INGEST_KEY", "ACTIVITY_INGEST_KEY")],
    "tbhelp": [("GEMINI_API_KEY", "GEMINI_API_KEY"), ("NEXTAUTH_SECRET", "CLOUD_NEXTAUTH_SECRET"),
               ("STRAPI_ADMIN_TOKEN", "STRAPI_ADMIN_TOKEN"), ("ACTIVITY_INGEST_KEY", "ACTIVITY_INGEST_KEY")] + [(k, k) for k in (
                   "BREVO_API_KEY", "BREVO_SMS_SENDER", "NOTIFICATION_EMAIL_FROM", "TWILIO_ACCOUNT_SID",
                   "TWILIO_AUTH_TOKEN", "TWILIO_PHONE_NUMBER", "PUSHOVER_APP_TOKEN", "PUSHOVER_USER_KEY",
                   "NOTIFICATION_STRAPI_KEY", "NOTIFICATION_CRON_SECRET", "TREND_STRAPI_TOKEN")],
    "tbactivity": [(k, k) for k in ("ACTIVITY_DB_PASSWORD", "ACTIVITY_INGEST_KEY", "ACTIVITY_IP_SALT", "STRAPI_READ_TOKEN")],
    "tbblog/strapi": [("DATABASE_PASSWORD", "TBBLOG_DB_PASSWORD"), ("APP_KEYS", "TBBLOG_APP_KEYS"),
                      ("API_TOKEN_SALT", "TBBLOG_API_TOKEN_SALT"), ("ADMIN_JWT_SECRET", "TBBLOG_ADMIN_JWT_SECRET"),
                      ("TRANSFER_TOKEN_SALT", "TBBLOG_TRANSFER_TOKEN_SALT"), ("JWT_SECRET", "TBBLOG_JWT_SECRET"),
                      ("ENCRYPTION_KEY", "TBBLOG_ENCRYPTION_KEY")],
    "tbblog/web": [("AUTH_SECRET", "TBBLOG_AUTH_SECRET"), ("REVALIDATE_SECRET", "TBBLOG_REVALIDATE_SECRET")],
    "tbtrend": [("DATABASE_PASSWORD", "TBTREND_DB_PASSWORD"), ("APP_KEYS", "TBTREND_APP_KEYS"),
                ("API_TOKEN_SALT", "TBTREND_API_TOKEN_SALT"), ("ADMIN_JWT_SECRET", "TBTREND_ADMIN_JWT_SECRET"),
                ("TRANSFER_TOKEN_SALT", "TBTREND_TRANSFER_TOKEN_SALT"), ("JWT_SECRET", "TBTREND_JWT_SECRET"),
                ("ENCRYPTION_KEY", "TBTREND_ENCRYPTION_KEY")],
}
# A blog installed by hand before tbown had it (tbblog/strapi.env.local, tbblog/web.env.local): its secrets are
# taken into secrets.env the first time, so the database password, logins, API tokens and webhook keep working
LEGACY = {"tbblog/strapi": "tbblog/strapi.env.local", "tbblog/web": "tbblog/web.env.local"}


def rnd(n=40):
    return "".join(secrets.choice(string.ascii_letters + string.digits) for _ in range(n))


def read_kv(path):
    vals = {}
    if os.path.isfile(path):
        for line in open(path):
            m = re.match(r"^\s*([A-Z_][A-Z0-9_]*)\s*=(.*)$", line.rstrip("\n"))
            if m:
                vals[m.group(1)] = m.group(2).strip()
    return vals


def write_private(path, text):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as fh:
        fh.write(text)
    os.chmod(path, 0o600)


def template(env, vals):
    """The secrets.env layout; scripts/apply.sh on the dev box writes it the same way (empty passwords)."""
    out = [f"# secrets.env - keys and passwords of the {env} environment. chmod 600.",
           "# Never in git, never in email. Keep a copy in your password vault.",
           "# After a change: bash scripts/03-make-passwords.sh && ./deploy-all.sh",
           "", "# === Keys you paste (empty = that feature is off) ==="]
    for k, c in KEYS:
        out += [f"# {c}", f"{k}={vals.get(k, '')}"]
    out += ["", "# === Passwords: made by scripts/03-make-passwords.sh where this environment runs, the first time ===",
            "# Leave them empty here. Never change one after the first deploy."]
    out += [f"{k}={vals.get(k, '')}" for k in PASSWORDS]
    out += ["", "# === The blog's passwords (only with BLOG_HOST): made the same way, or taken from a blog installed by hand ==="]
    out += [f"{k}={vals.get(k, '')}" for k in BLOG_PASSWORDS]
    out += ["", "# === Project trends' passwords (only with TRENDS=yes): made the same way ==="]
    out += [f"{k}={vals.get(k, '')}" for k in TREND_PASSWORDS]
    return "\n".join(out) + "\n"


def main():
    if not os.path.isfile(SECRETS):
        print(f"No {SECRETS} - this environment folder is incomplete (scripts/apply.sh on the dev box makes it).")
        return 1
    env = read_kv(os.path.join(ENV_DIR, "environment.env")).get("ENVIRONMENT", "?")
    vals = read_kv(SECRETS)
    # A value that is only in a stack's .secrets.env (pasted there by hand, or secrets.env replaced) is taken
    # back into secrets.env instead of being wiped when the stack files are written again below
    adopted = []
    for stack, pairs in STACKS.items():
        old = read_kv(os.path.join(ENV_DIR, stack, ".secrets.env"))
        if stack in LEGACY:
            old = {**{k: x for k, x in read_kv(os.path.join(ENV_DIR, LEGACY[stack])).items() if "CHANGE_ME" not in x}, **old}
        for name, src in pairs:
            if not vals.get(src) and old.get(name):
                vals[src] = old[name]
                adopted.append(src)
    # A database container already on this server means its volume has passwords from an earlier secrets.env
    # (deploy-all.sh makes the empty volume first, so the volume alone says nothing)
    if not vals.get("STRAPI_DB_PASSWORD") and os.system("docker inspect tbpgdb >/dev/null 2>&1") == 0:
        print("STOP: this secrets.env has no database passwords, but a Timebars database (tbpgdb) already runs on this")
        print("server. New passwords would not match that database. Copy the secrets.env of the folder that made it")
        print("(or your vault copy) here. Only if that data is not needed: the Important note before guide step 7.3.")
        return 1
    blog = os.path.isdir(os.path.join(ENV_DIR, "tbblog"))
    if blog and not vals.get("TBBLOG_DB_PASSWORD") and os.system("docker inspect tbblog-strapi >/dev/null 2>&1") == 0:
        print("STOP: a blog (tbblog-strapi) already runs on this server, but neither secrets.env nor tbblog/strapi.env.local")
        print("has its database password. Put its values in secrets.env (TBBLOG_*), or copy strapi.env.local and web.env.local")
        print("of that install into $TB/tbblog/, then run this again.")
        return 1
    trend = os.path.isdir(os.path.join(ENV_DIR, "tbtrend"))
    if trend and not vals.get("TBTREND_DB_PASSWORD") and os.system("docker inspect tbtrend-strapi >/dev/null 2>&1") == 0:
        print("STOP: the trend Strapi (tbtrend-strapi) already runs on this server, but secrets.env has no TBTREND_DB_PASSWORD.")
        print("Copy the TBTREND_* lines of the secrets.env that made it (or your vault copy) here, then run this again.")
        return 1
    made = []
    for k in PASSWORDS + (BLOG_PASSWORDS if blog else []) + (TREND_PASSWORDS if trend else []):
        if not vals.get(k):
            vals[k] = ",".join(rnd(32) for _ in range(4)) if k.endswith("APP_KEYS") else rnd()
            made.append(k)
    if adopted:
        print(f"Taken back into secrets.env from the stacks' .secrets.env (or a blog installed by hand): {', '.join(sorted(set(adopted)))}")
    generated = list(made)
    made += [k for k in dict.fromkeys(adopted) if k not in made]
    if made:
        # keep the user's layout: rewrite the known lines in place, append any that are missing
        lines = open(SECRETS).read().splitlines()
        done = set()
        for i, line in enumerate(lines):
            m = re.match(r"^\s*([A-Z_][A-Z0-9_]*)\s*=", line)
            if m and m.group(1) in made:
                lines[i] = f"{m.group(1)}={vals[m.group(1)]}"
                done.add(m.group(1))
        lines += [f"{k}={vals[k]}" for k in made if k not in done]
        write_private(SECRETS, "\n".join(lines) + "\n")
        if generated:
            print(f"Made on this machine for {env}: {', '.join(generated)}")
    else:
        os.chmod(SECRETS, 0o600)
    for stack, pairs in STACKS.items():
        d = os.path.join(ENV_DIR, stack)
        if os.path.isdir(d):
            text = [f"# {stack}/.secrets.env - written by scripts/make-secrets.py from ../secrets.env. Edit secrets.env, not this."]
            text += [f"{name}={vals.get(src, '')}" for name, src in pairs]
            write_private(os.path.join(d, ".secrets.env"), "\n".join(text) + "\n")
    missing = [k for k, _ in KEYS if not vals.get(k)]
    if missing:
        print(f"Empty keys in secrets.env (those features stay off): {', '.join(missing)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
