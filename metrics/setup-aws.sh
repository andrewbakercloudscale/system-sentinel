#!/bin/bash
# Sets up System Sentinel fleet metrics in your own AWS account: the bucket the Macs write to,
# their certificate sign-in, the merge job, Athena, and the console behind a passkey sign-in.
# Run it again any time to update; it changes only this stack and its site.
#
#   bash metrics/setup-aws.sh --aws-profile P --region af-south-1 --stack system-sentinel \
#       --admin-email it-lead@example.com --domain sentinel.example.com \
#       --ca-cert mdm-issuing-ca.pem
#
#   --ca-cert FILE   the public certificate of the authority that issues the Macs' certificates
#                    (your MDM's SCEP/PKI issuing CA). Needed the first time only.
#   --pilot-ca       instead: make (or reuse) a pilot authority in ~/.system-sentinel-metrics-ca,
#                    for a few Macs without MDM (then metrics/make-setup.sh --pilot SERIAL)
#   --domain NAME    optional. Asks ACM (us-east-1) for a certificate and prints the two DNS
#                    records to add: one to prove the name, one to point it at the console.
#   --auth-prefix P  sign-in page name, P.auth.REGION.amazoncognito.com (default: STACK-ACCOUNT).
#                    Passkeys belong to this name: never change it after the first run.
#   --time-zone TZ   hours on the console (default Africa/Johannesburg)
#   --site-only      just upload the console's files
#
# What it costs at 2,000 Macs (af-south-1, rough): S3 requests and storage ~$15/month, the merge
# job ~$5, Athena a few dollars, Cognito free under 10,000 users, CloudFront pennies.
# Needs: aws CLI v2, signed in with rights to create IAM roles, S3, Lambda, Glue, Athena,
# Cognito, API Gateway, CloudFront, ACM and Roles Anywhere.
set -euo pipefail
cd "$(dirname "$0")"

AWSP="" REGION="" STACK="system-sentinel" EMAIL="" DOMAIN="" CACERT="" PILOT=0 PREFIX="" TZ_="Africa/Johannesburg" SITEONLY=0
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
        --auth-prefix) PREFIX=$2; shift 2 ;;
        --time-zone) TZ_=$2; shift 2 ;;
        --site-only) SITEONLY=1; shift ;;
        -h|--help) sed -n '2,27p' "$0"; exit 0 ;;
        *) die "unknown option $1 (see --help)" ;;
    esac
done
[[ -n $REGION ]] || die "--region is required"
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

    # --- Console address -----------------------------------------------------------------
    [[ -n $PREFIX ]] || PREFIX=$( (aws cloudformation describe-stacks --stack-name "$STACK" \
        --query "Stacks[0].Parameters[?ParameterKey=='AuthPrefix'].ParameterValue" --output text 2>/dev/null || true) | grep -v None || true)
    [[ -n $PREFIX ]] || PREFIX=$(echo "$STACK-$ACCOUNT" | tr 'A-Z_' 'a-z-')
    if [[ $exists == 0 ]]; then
        [[ -n $EMAIL ]] || die "first run: give --admin-email"
    else
        [[ -n $EMAIL ]] || EMAIL=$(aws cloudformation describe-stacks --stack-name "$STACK" \
            --query "Stacks[0].Parameters[?ParameterKey=='AdminEmail'].ParameterValue" --output text)
    fi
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
        aws s3api create-bucket --bucket "$DEPLOY" --create-bucket-configuration "LocationConstraint=$REGION" >/dev/null
        aws s3api put-public-access-block --bucket "$DEPLOY" --public-access-block-configuration \
            BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
        aws s3api put-bucket-lifecycle-configuration --bucket "$DEPLOY" --lifecycle-configuration \
            '{"Rules":[{"ID":"old","Status":"Enabled","Filter":{"Prefix":""},"Expiration":{"Days":30}}]}'
        echo "== made $DEPLOY for the job code"
    fi
    T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
    aws cloudformation package --template-file template.yaml --s3-bucket "$DEPLOY" --s3-prefix "$STACK" \
        --output-template-file "$T/packaged.yaml" >/dev/null
    params=("AdminEmail=$EMAIL" "AuthPrefix=$PREFIX" "TimeZone=$TZ_" "ConsoleDomain=$DOMAIN" "CertificateArn=$CERTARN")
    # Left out, a parameter keeps its value from the last run (the authority, here).
    [[ $CAPARAM == "CACertificate=__keep__" ]] || params+=("$CAPARAM")
    aws cloudformation deploy --stack-name "$STACK" --template-file "$T/packaged.yaml" --capabilities CAPABILITY_IAM \
        --parameter-overrides "${params[@]}" --no-fail-on-empty-changeset
    echo "== stack $STACK is up to date"
fi

# --- Console files -------------------------------------------------------------------------
SITE=$(out SiteBucketName); DIST=$(out DistributionId)
cat > console/config.json <<EOF
{"region": "$(out Region)", "authDomain": "$(out AuthDomain)", "clientId": "$(out ClientId)", "url": "$(out ConsoleURL)"}
EOF
aws s3 sync console/ "s3://$SITE/" --delete --only-show-errors --cache-control "no-cache"
rm -f console/config.json
aws cloudfront create-invalidation --distribution-id "$DIST" --paths "/*" >/dev/null
echo "== console files uploaded"

URL=$(out ConsoleURL)
echo
echo "Console:  $URL"
if [[ -n $DOMAIN ]]; then
    echo "DNS:      CNAME  $DOMAIN  ->  $(out CloudFrontDomain)   (Cloudflare: DNS only, grey cloud)"
fi
echo "Sign in:  $EMAIL gets an email from Cognito with a one-time password. Sign in, set a password,"
echo "          then choose 'Add a passkey' in the console; after that, sign in with the passkey."
echo "Macs:     bash metrics/make-setup.sh --stack $STACK --aws-profile ${AWSP:-default} --region $REGION ..."
echo "People:   aws s3 cp people.csv s3://$(out BucketName)/directory/people.csv   (serial,person,department,office)"
