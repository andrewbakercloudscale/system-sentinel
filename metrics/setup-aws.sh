#!/bin/bash
# Sets up System Sentinel fleet metrics in your own AWS account: the bucket the Macs write to,
# their certificate sign-in, the merge job, Athena, and the console with its own sign-in
# (passkeys, 6-digit codes by email from the --mail-from address, invite links).
# Run it again any time to update; it changes only this stack and its site.
#
#   bash metrics/setup-aws.sh --aws-profile P --region af-south-1 --stack system-sentinel \
#       --admin-email it-lead@example.com --domain sentinel.example.com \
#       --mail-from sentinel@example.com --ca-cert mdm-issuing-ca.pem
#
#   --ca-cert FILE   the public certificate of the authority that issues the Macs' certificates
#                    (your MDM's SCEP/PKI issuing CA). Needed the first time only.
#   --pilot-ca       instead: make (or reuse) a pilot authority in ~/.system-sentinel-metrics-ca,
#                    for a few Macs without MDM (then metrics/make-setup.sh --pilot SERIAL)
#   --domain NAME    optional. Asks ACM (us-east-1) for a certificate and prints the two DNS
#                    records to add: one to prove the name, one to point it at the console.
#                    Give it again on every run: left out, the console loses that address.
#   --admin-email E  invite this person as an admin (they invite everyone else from the console's
#                    People page) with a one-time link, valid 7 days. Emailed to them once the
#                    --mail-from address is verified in SES; until then printed for you to send yourself
#   --invite E       the same, for anyone else, any time later
#   --remove E       take someone's access away, with their passkeys
#   --mail-from A    address the 6-digit sign-in codes come from. Prints 3 DNS records for its
#                    domain (Amazon SES). Without it, people sign in with passkeys and invite links.
#                    SES starts in "sandbox": codes then reach only addresses on that domain,
#                    which is usually everyone you would invite. Ask AWS for production access if not.
#   --time-zone TZ   hours on the console (default Africa/Johannesburg). Give it again on every run:
#                    left out, it goes back to the default.
#   --keep-days N    days the merged reports the console reads are kept (default 760: two years for the Mac types and Power views)
#   --raw-days N     days each Mac's own uploads are kept once merged (default 7). These hold
#                    the serial number in their names, even from Macs set to MetricsAnonymous.
#   --netdiag-days N days the network checks people run ("Diagnose my network") are kept (default 90)
#                    Left out on a later run, these keep the value they had.
#   --site-only      just upload the console's files (and do --invite / --remove); no stack update
#
# Passkeys belong to the console's address. Moving to a new --domain means each person
# adds a passkey again there (sign in with a code or an invite link first).
#
# What it costs at 2,000 Macs (af-south-1, rough): S3 requests are most of it, about 400,000 uploads
# a day, ~$75/month at the 2-minute default (MetricsUploadMinutes 10 is a fifth of that). The merge
# job, Athena, sign-in (Lambda, DynamoDB, SES) and CloudFront add a few dollars.
# Needs: aws CLI v2, signed in with rights to create IAM roles, S3, Lambda, Glue, Athena,
# DynamoDB, Secrets Manager, SES, API Gateway, CloudFront, ACM and Roles Anywhere.
set -euo pipefail
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"   # for --help, after the cd below
cd "$(dirname "$0")"

AWSP="" REGION="" STACK="system-sentinel" EMAIL="" DOMAIN="" CACERT="" PILOT=0 MAILFROM="" INVITE="" REMOVE="" TZ_="Africa/Johannesburg" SITEONLY=0 KEEPDAYS="" RAWDAYS="" NETDIAGDAYS=""
die() { echo "!! $*" >&2; exit 1; }
while [[ $# -gt 0 ]]; do
    case "$1" in
        --aws-profile) AWSP=$2; shift 2 ;;
        --region) REGION=$2; shift 2 ;;
        --stack) STACK=$2; shift 2 ;;
        --admin-email) EMAIL=$2; shift 2 ;;
        --domain) DOMAIN=$2; shift 2 ;;
        --ca-cert) CACERT=$2; shift 2 ;;
        --pilot-ca) PILOT=1; shift ;;
        --mail-from) MAILFROM=$2; shift 2 ;;
        --invite) INVITE=$2; shift 2 ;;
        --remove) REMOVE=$2; shift 2 ;;
        --time-zone) TZ_=$2; shift 2 ;;
        --keep-days) KEEPDAYS=$2; shift 2 ;;
        --raw-days) RAWDAYS=$2; shift 2 ;;
        --netdiag-days) NETDIAGDAYS=$2; shift 2 ;;
        --site-only) SITEONLY=1; shift ;;
        -h|--help) awk 'NR > 1 && /^set -euo/ { exit } NR > 1' "$SELF"; exit 0 ;;
        *) die "unknown option $1 (see --help)" ;;
    esac
done
[[ -n $REGION ]] || die "--region is required"
[[ -z $KEEPDAYS || $KEEPDAYS =~ ^[1-9][0-9]*$ ]] || die "--keep-days must be a whole number of days"
[[ -z $RAWDAYS || $RAWDAYS =~ ^[1-9][0-9]*$ ]] || die "--raw-days must be a whole number of days"
[[ -z $NETDIAGDAYS || $NETDIAGDAYS =~ ^[1-9][0-9]*$ ]] || die "--netdiag-days must be a whole number of days"
aws() { command aws --region "$REGION" ${AWSP:+--profile "$AWSP"} "$@"; }
ACCOUNT=$(aws sts get-caller-identity --query Account --output text) || die "not signed in to AWS"
echo "== account $ACCOUNT, region $REGION, stack $STACK"

out() { aws cloudformation describe-stacks --stack-name "$STACK" --query "Stacks[0].Outputs[?OutputKey=='$1'].OutputValue" --output text; }
exists=0; aws cloudformation describe-stacks --stack-name "$STACK" >/dev/null 2>&1 && exists=1

if [[ $SITEONLY == 0 ]]; then
    # --- The Macs' certificate authority -------------------------------------------------
    if [[ $PILOT == 1 ]]; then
        CA="$HOME/.system-sentinel-metrics-ca"
        mkdir -p "$CA"; chmod 700 "$CA"
        if [[ ! -f $CA/ca.key ]]; then
            (umask 077; openssl req -x509 -newkey rsa:3072 -sha256 -nodes -days 365 -keyout "$CA/ca.key" -out "$CA/ca.pem" \
                -subj "/CN=System Sentinel Pilot CA" -addext "basicConstraints=critical,CA:true,pathlen:0" \
                -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null)
            echo "== new pilot authority in $CA (keep ca.key private; back it up)"
        fi
        CACERT="$CA/ca.pem"
    fi
    if [[ -n $CACERT ]]; then
        openssl x509 -in "$CACERT" -noout 2>/dev/null || die "$CACERT is not a PEM certificate"
        grep -q "PRIVATE KEY" "$CACERT" && die "$CACERT holds a private key; give the public certificate only"
        CAPARAM="CACertificate=$(cat "$CACERT")"
    elif [[ $exists == 1 ]]; then
        CAPARAM="CACertificate=__keep__"
    else
        die "first run: give --ca-cert FILE (your MDM's issuing CA) or --pilot-ca"
    fi

    # --- Sign-in mail -----------------------------------------------------------------
    [[ -n $MAILFROM || $exists == 0 ]] || MAILFROM=$( (aws cloudformation describe-stacks --stack-name "$STACK" \
        --query "Stacks[0].Parameters[?ParameterKey=='MailFrom'].ParameterValue" --output text 2>/dev/null || true) | grep -v None || true)
    [[ -z $MAILFROM || $MAILFROM == *@*.* ]] || die "--mail-from must be an email address"
    CERTARN=""
    if [[ -n $DOMAIN ]]; then
        acm() { command aws --region us-east-1 ${AWSP:+--profile "$AWSP"} acm "$@"; }
        CERTARN=$(acm list-certificates --certificate-statuses ISSUED PENDING_VALIDATION \
            --query "CertificateSummaryList[?DomainName=='$DOMAIN'].CertificateArn | [0]" --output text)
        if [[ $CERTARN == None || -z $CERTARN ]]; then
            CERTARN=$(acm request-certificate --domain-name "$DOMAIN" --validation-method DNS --query CertificateArn --output text)
            echo "== asked ACM for a certificate for $DOMAIN"; sleep 10
        fi
        if [[ $(acm describe-certificate --certificate-arn "$CERTARN" --query Certificate.Status --output text) != ISSUED ]]; then
            rec=$(acm describe-certificate --certificate-arn "$CERTARN" \
                --query "Certificate.DomainValidationOptions[0].ResourceRecord.[Name,Value]" --output text)
            echo
            echo "   Add this DNS record so AWS can check you own $DOMAIN (Cloudflare: DNS only, grey cloud):"
            echo "     CNAME  $(cut -f1 <<<"$rec")  ->  $(cut -f2 <<<"$rec")"
            echo "   Waiting for it (usually a few minutes; stops after about an hour)..."
            acm wait certificate-validated --certificate-arn "$CERTARN" || die "certificate not validated yet; add the record and run again"
        fi
        echo "== certificate for $DOMAIN is issued"
    fi

    # --- Deploy --------------------------------------------------------------------------
    DEPLOY="system-sentinel-deploy-$ACCOUNT-$REGION"
    if ! aws s3api head-bucket --bucket "$DEPLOY" >/dev/null 2>&1; then
        # us-east-1 refuses a LocationConstraint; every other region needs one.
        if [[ $REGION == us-east-1 ]]; then aws s3api create-bucket --bucket "$DEPLOY" >/dev/null
        else aws s3api create-bucket --bucket "$DEPLOY" --create-bucket-configuration "LocationConstraint=$REGION" >/dev/null; fi
        aws s3api put-public-access-block --bucket "$DEPLOY" --public-access-block-configuration \
            BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
        aws s3api put-bucket-lifecycle-configuration --bucket "$DEPLOY" --lifecycle-configuration \
            '{"Rules":[{"ID":"old","Status":"Enabled","Filter":{"Prefix":""},"Expiration":{"Days":30}}]}'
        echo "== made $DEPLOY for the job code"
    fi
    T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
    # Python's caches (from running the code locally) would go into the zips too.
    find lambda -name __pycache__ -type d -prune -exec rm -rf {} +
    aws cloudformation package --template-file template.yaml --s3-bucket "$DEPLOY" --s3-prefix "$STACK" \
        --output-template-file "$T/packaged.yaml" >/dev/null
    params=("MailFrom=$MAILFROM" "TimeZone=$TZ_" "ConsoleDomain=$DOMAIN" "CertificateArn=$CERTARN")
    [[ -z $KEEPDAYS ]] || params+=("KeepDays=$KEEPDAYS")
    [[ -z $RAWDAYS ]] || params+=("RawDays=$RAWDAYS")
    [[ -z $NETDIAGDAYS ]] || params+=("NetDiagDays=$NETDIAGDAYS")
    # Left out, a parameter keeps its value from the last run (the authority, here).
    [[ $CAPARAM == "CACertificate=__keep__" ]] || params+=("$CAPARAM")
    aws cloudformation deploy --stack-name "$STACK" --template-file "$T/packaged.yaml" --capabilities CAPABILITY_IAM \
        --parameter-overrides "${params[@]}" --no-fail-on-empty-changeset
    echo "== stack $STACK is up to date"
fi

# --- Sign-in check for /r/ answers: CloudFront needs the session secret -------------------
# Copied from Secrets Manager into the CloudFront key value store whenever they differ. Passed
# in an owner-only temporary file, never on a command line or in this script's output.
KVS=$(out ResultKeysArn); SECARN=$(out SessionSecretArn)
if [[ $KVS == arn:* && $SECARN == arn:* ]]; then
    python3 - "$KVS" "$SECARN" "$REGION" "$AWSP" <<'PY' || die "could not copy the session secret to CloudFront"
import json, os, subprocess, sys, tempfile
kvs, sec, region, profile = sys.argv[1:5]
base = ["aws", "--region", region] + (["--profile", profile] if profile else [])
def aws(*a, stdin=None):
    r = subprocess.run([*base, *a, "--output", "json"], input=stdin, capture_output=True, text=True)
    if r.returncode: sys.exit(r.stderr.strip())
    return json.loads(r.stdout or "{}")
want = aws("secretsmanager", "get-secret-value", "--secret-id", sec)["SecretString"]
etag = aws("cloudfront-keyvaluestore", "describe-key-value-store", "--kvs-arn", kvs)["ETag"]
have = subprocess.run([*base, "cloudfront-keyvaluestore", "get-key", "--kvs-arn", kvs, "--key", "session",
                       "--output", "json"], capture_output=True, text=True)
if have.returncode or json.loads(have.stdout).get("Value") != want:
    with tempfile.TemporaryDirectory() as d:   # owner-only folder, gone afterwards
        f = os.path.join(d, "put.json")
        with open(os.open(f, os.O_WRONLY | os.O_CREAT, 0o600), "w") as h:
            json.dump({"KvsARN": kvs, "Key": "session", "Value": want, "IfMatch": etag}, h)
        aws("cloudfront-keyvaluestore", "put-key", "--cli-input-json", "file://" + f)
    print("== sign-in check for /r/ answers: secret copied to CloudFront")
else:
    print("== sign-in check for /r/ answers: up to date")
PY
fi

# --- Console files -------------------------------------------------------------------------
SITE=$(out SiteBucketName); DIST=$(out DistributionId)
cat > console/config.json <<EOF
{"region": "$(out Region)", "url": "$(out ConsoleURL)"}
EOF
aws s3 sync console/ "s3://$SITE/" --delete --exclude "r/*" --only-show-errors --cache-control "no-cache"
rm -f console/config.json
aws cloudfront create-invalidation --distribution-id "$DIST" --paths "/*" >/dev/null
echo "== console files uploaded"

URL=$(out ConsoleURL)
echo
echo "Console:  $URL"
if [[ -n $DOMAIN ]]; then
    echo "DNS:      CNAME  $DOMAIN  ->  $(out CloudFrontDomain)   (Cloudflare: DNS only, grey cloud)"
fi
DKIM=$(out MailDkim 2>/dev/null | grep -v None || true)
# --site-only skips the stack update, so the address comes from the stack itself.
[[ -n $MAILFROM ]] || MAILFROM=$( (aws cloudformation describe-stacks --stack-name "$STACK" \
    --query "Stacks[0].Parameters[?ParameterKey=='MailFrom'].ParameterValue" --output text 2>/dev/null || true) | grep -v None || true)
if [[ -n $DKIM && -n $MAILFROM ]]; then
    st=$(aws sesv2 get-email-identity --email-identity "${MAILFROM#*@}" --query DkimAttributes.Status --output text 2>/dev/null || echo PENDING)
    if [[ $st != SUCCESS ]]; then
        echo "Mail:     add these 3 CNAME records for ${MAILFROM#*@} (Cloudflare: DNS only, grey cloud) so the codes can be sent:"
        for r in $DKIM; do echo "            ${r%%=*}  ->  ${r#*=}"; done
    else
        echo "Mail:     6-digit codes come from $MAILFROM"
    fi
fi
echo "Macs:     bash metrics/make-setup.sh --stack $STACK --aws-profile ${AWSP:-default} --region $REGION ..."
echo "People:   aws s3 cp people.csv s3://$(out BucketName)/directory/people.csv   (serial,person,department,office)"

# --- People ------------------------------------------------------------------------------------
TABLE=$(out AuthTableName)
invite() {
    local email tok hash
    email=$(tr 'A-Z' 'a-z' <<<"$1" | tr -d ' ')
    [[ $email == *@*.* ]] || die "$1 is not an email address"
    aws dynamodb update-item --table-name "$TABLE" --key "{\"pk\":{\"S\":\"user#$email\"}}" \
        --update-expression "SET email = :e, added = if_not_exists(added, :t)${2:+, admin = :a}" \
        --expression-attribute-values "{\":e\":{\"S\":\"$email\"},\":t\":{\"N\":\"$(date +%s)\"}${2:+,\":a\":{\"BOOL\":true\}}}"
    tok=$(openssl rand 32 | base64 | tr '+/' '-_' | tr -d '=\n')
    hash=$(printf 'invite\0%s' "$tok" | shasum -a 256 | cut -d' ' -f1)
    aws dynamodb put-item --table-name "$TABLE" --item "{\"pk\":{\"S\":\"invite#$hash\"},\"email\":{\"S\":\"$email\"},\"ttl\":{\"N\":\"$(( $(date +%s) + 7*86400 ))\"}}"
    local from link="${URL}#invite=$tok"
    from=$( (aws cloudformation describe-stacks --stack-name "$STACK" \
        --query "Stacks[0].Parameters[?ParameterKey=='MailFrom'].ParameterValue" --output text 2>/dev/null || true) | grep -v None || true)
    echo
    if [[ -n $from ]] && [[ $(aws sesv2 get-email-identity --email-identity "${from#*@}" --query VerifiedForSendingStatus --output text 2>/dev/null) == True ]]; then
        local body="You have been invited to System Sentinel Fleet.

Open this link on your phone or computer. It signs you in and asks you to add a passkey (Face ID, Touch ID or your device passcode):

$link

The link works once, within 7 days. After that, sign in at $URL with the passkey, or with a 6-digit code sent to this address."
        local msg; msg=$(python3 -c 'import json,sys; print(json.dumps({"Simple":{"Subject":{"Data":"Your System Sentinel Fleet invitation"},"Body":{"Text":{"Data":sys.argv[1]}}}}))' "$body")
        aws sesv2 send-email --from-email-address "System Sentinel <$from>" --destination "ToAddresses=$email" --content "$msg" >/dev/null
        echo "Invite:   emailed to $email (the link works once, within 7 days)"
    else
        echo "Invite:   $email can open this link once, within 7 days, and add a passkey:"
        echo "          $link"
        echo "          Send it to them yourself (it is a key: send it only to them). Once the mail"
        echo "          records are in, --invite emails it instead."
    fi
}
if [[ -n $REMOVE ]]; then
    email=$(tr 'A-Z' 'a-z' <<<"$REMOVE" | tr -d ' ')
    creds=$(aws dynamodb get-item --table-name "$TABLE" --key "{\"pk\":{\"S\":\"user#$email\"}}" --query 'Item.creds.SS' --output text 2>/dev/null | grep -v None || true)
    for c in $creds; do aws dynamodb delete-item --table-name "$TABLE" --key "{\"pk\":{\"S\":\"cred#$c\"}}"; done
    aws dynamodb delete-item --table-name "$TABLE" --key "{\"pk\":{\"S\":\"user#$email\"}}"
    echo "Removed:  $email and their passkeys (a session already open ends within 12 hours)"
fi
[[ -z $EMAIL ]] || invite "$EMAIL" admin   # an admin: invites and removes others from the console's People page
[[ -z $INVITE ]] || invite "$INVITE"
