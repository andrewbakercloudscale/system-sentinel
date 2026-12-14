#!/bin/bash
# Checks, before metrics/setup-aws.sh, that this Mac and AWS account are ready for the
# System Sentinel Fleet stack. Read-only: it creates, changes and deletes nothing in AWS or
# on this Mac. See metrics/INSTALL-AWS.md.
#
#   bash metrics/scripts/aws-prereqs.sh --aws-profile P --region af-south-1 \
#       [--stack system-sentinel] [--ca-cert issuing-ca.pem] [--mail-from sentinel@example.com] \
#       [--domain sentinel.example.com]
#
# Exit 0: no failures (warnings may remain). Exit 1: at least one check failed.
# Exit 2: wrong arguments.
#
# The permission check uses IAM's policy simulator against your own identity. It sees your
# identity policies but may not reflect Organizations SCPs, permission boundaries or session
# policies, so a pass here is a good sign, not a guarantee. A real deploy is the final test.
set -uo pipefail

AWSP="" REGION="" STACK="system-sentinel" CACERT="" MAILFROM="" DOMAIN=""
usage() { sed -n '2,15p' "$0"; }
while [[ $# -gt 0 ]]; do
    case "$1" in
        --aws-profile) AWSP=${2:-}; shift 2 ;;
        --region) REGION=${2:-}; shift 2 ;;
        --stack) STACK=${2:-}; shift 2 ;;
        --ca-cert) CACERT=${2:-}; shift 2 ;;
        --mail-from) MAILFROM=${2:-}; shift 2 ;;
        --domain) DOMAIN=${2:-}; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown option $1" >&2; usage >&2; exit 2 ;;
    esac
done
[[ -n $REGION ]] || { echo "--region is required" >&2; usage >&2; exit 2; }

PASS=0 WARN=0 FAIL=0
ok()   { PASS=$((PASS + 1)); echo "  ok    $*"; }
warn() { WARN=$((WARN + 1)); echo "  WARN  $*"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL  $*"; }
section() { echo; echo "== $*"; }
aws_() { command aws --region "$REGION" ${AWSP:+--profile "$AWSP"} "$@"; }

# --- Tools on this Mac ----------------------------------------------------------------------
section "Tools on this Mac"
if command -v aws >/dev/null 2>&1; then
    v=$(aws --version 2>&1 | sed -n 's#^aws-cli/\([0-9][0-9.]*\).*#\1#p')
    case "$v" in
        2.*) ok "AWS CLI $v" ;;
        "") fail "aws found but its version could not be read: $(aws --version 2>&1 | head -1)" ;;
        *) fail "AWS CLI $v: version 2 is required (https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html)" ;;
    esac
else
    fail "AWS CLI not found: install version 2"
fi
for t in openssl python3 shasum base64; do
    if command -v "$t" >/dev/null 2>&1; then ok "$t"; else fail "$t not found (setup-aws.sh needs it)"; fi
done
for t in plutil uuidgen; do
    if command -v "$t" >/dev/null 2>&1; then ok "$t"; else warn "$t not found: make-setup.sh (the Mac profiles) needs macOS"; fi
done

if ! command -v aws >/dev/null 2>&1; then
    echo; echo "Result: $PASS ok, $WARN warnings, $FAIL failed (stopped: no AWS CLI)"; exit 1
fi

# --- Who you are signed in as -------------------------------------------------------------
section "AWS identity (profile ${AWSP:-default}, region $REGION)"
ID=$(aws_ sts get-caller-identity --output text --query '[Account,Arn]' 2>&1)
if [[ $? -ne 0 ]]; then
    fail "not signed in: $(head -1 <<<"$ID")"
    echo "        Try: aws sso login ${AWSP:+--profile $AWSP}   (or aws configure ${AWSP:+--profile $AWSP})"
    echo; echo "Result: $PASS ok, $WARN warnings, $FAIL failed (stopped: no credentials)"; exit 1
fi
ACCOUNT=$(cut -f1 <<<"$ID"); ARN=$(cut -f2 <<<"$ID")
ok "account $ACCOUNT as $ARN"
[[ $ARN == *":root" ]] && warn "signed in as the account's root user: use an IAM role or user instead"

# --- Region --------------------------------------------------------------------------------
section "Region $REGION"
# Both asked in us-east-1: a region that is not enabled cannot answer for itself.
glob() { command aws --region us-east-1 ${AWSP:+--profile "$AWSP"} "$@"; }
st=$(glob account get-region-opt-status --region-name "$REGION" --query RegionOptStatus --output text 2>/dev/null) \
    || st=$(glob ec2 describe-regions --all-regions --region-names "$REGION" --query 'Regions[0].OptInStatus' --output text 2>/dev/null) \
    || st=""
case "$st" in
    ENABLED|ENABLED_BY_DEFAULT|opt-in-not-required|opted-in) ok "enabled ($st)" ;;
    DISABLED|not-opted-in) fail "not enabled for this account: AWS console → Account → AWS Regions → $REGION → Enable (takes minutes to hours)" ;;
    ENABLING) warn "being enabled now: wait until it shows Enabled" ;;
    "") warn "could not read the region's status (needs account:GetRegionOptStatus or ec2:DescribeRegions); the checks below still test it" ;;
    *) warn "region status: $st" ;;
esac
for probe in "rolesanywhere list-trust-anchors --max-items 1" "athena list-work-groups --max-results 1" \
             "glue get-databases --max-results 1" "sesv2 get-account" "apigatewayv2 get-apis --max-results 1" \
             "dynamodb list-tables --max-items 1" "lambda list-functions --max-items 1"; do
    # shellcheck disable=SC2086  # word splitting of the probe is intended
    if out=$(aws_ $probe 2>&1 >/dev/null); then
        ok "${probe%% *} answers in $REGION"
    elif grep -qiE "AccessDenied|not authorized|UnauthorizedOperation" <<<"$out"; then
        warn "${probe%% *}: access denied for this read (see the permission check below)"
    else
        fail "${probe%% *} in $REGION: $(head -1 <<<"$out")"
    fi
done

# --- What is there already ----------------------------------------------------------------
section "Existing resources"
if s=$(aws_ cloudformation describe-stacks --stack-name "$STACK" --query 'Stacks[0].StackStatus' --output text 2>/dev/null); then
    case "$s" in
        *COMPLETE) [[ $s == ROLLBACK_COMPLETE ]] \
            && fail "stack $STACK is in ROLLBACK_COMPLETE: delete it before deploying again (see INSTALL-AWS.md, Troubleshooting)" \
            || ok "stack $STACK exists ($s): setup-aws.sh will update it" ;;
        *IN_PROGRESS) warn "stack $STACK is busy ($s): wait for it to finish" ;;
        *) warn "stack $STACK status $s" ;;
    esac
    dom=$(aws_ cloudformation describe-stacks --stack-name "$STACK" \
        --query "Stacks[0].Parameters[?ParameterKey=='ConsoleDomain'].ParameterValue" --output text 2>/dev/null)
    tz=$(aws_ cloudformation describe-stacks --stack-name "$STACK" \
        --query "Stacks[0].Parameters[?ParameterKey=='TimeZone'].ParameterValue" --output text 2>/dev/null)
    if [[ -n $dom && $dom != None && $dom != "$DOMAIN" ]]; then
        warn "the stack uses --domain $dom: pass the same --domain on every setup-aws.sh run, or the console loses that address"
    fi
    [[ -n $tz && $tz != None ]] && echo "        (stack time zone: $tz; pass --time-zone $tz again on updates)"
else
    ok "no stack named $STACK yet: setup-aws.sh will create it (first run needs --ca-cert or --pilot-ca)"
    if aws_ glue get-database --name system_sentinel >/dev/null 2>&1; then
        fail "a Glue/Athena database named system_sentinel already exists in $REGION: another stack uses it, and a second stack in the same account and region cannot be made with setup-aws.sh as it stands"
    else
        ok "Athena database name system_sentinel is free"
    fi
fi
if [[ $REGION == us-east-1 ]] && ! aws_ s3api head-bucket --bucket "system-sentinel-deploy-$ACCOUNT-$REGION" >/dev/null 2>&1; then
    warn "us-east-1: setup-aws.sh creates its code bucket with a LocationConstraint, which us-east-1 refuses. Create it once yourself: aws s3api create-bucket --bucket system-sentinel-deploy-$ACCOUNT-us-east-1 ${AWSP:+--profile $AWSP} --region us-east-1"
fi

# --- Email (SES) ---------------------------------------------------------------------------
section "Email for sign-in codes"
if [[ -z $MAILFROM ]]; then
    echo "  (no --mail-from given: people sign in with invite links and passkeys only)"
else
    [[ $MAILFROM == *@*.* ]] && ok "--mail-from $MAILFROM" || fail "--mail-from must be an email address"
    prod=$(aws_ sesv2 get-account --query ProductionAccessEnabled --output text 2>/dev/null || echo "")
    case "$prod" in
        True) ok "SES production access is on in $REGION: codes can reach any address" ;;
        False) warn "SES is in sandbox in $REGION: codes reach only addresses on ${MAILFROM#*@} (or other verified identities). Request production access if admins use other domains" ;;
        *) warn "could not read SES account status in $REGION" ;;
    esac
    idst=$(aws_ sesv2 get-email-identity --email-identity "${MAILFROM#*@}" --query DkimAttributes.Status --output text 2>/dev/null || echo "")
    case "$idst" in
        SUCCESS) ok "${MAILFROM#*@} is already verified in SES" ;;
        "") ok "${MAILFROM#*@} is not in SES yet: the stack adds it and prints 3 DKIM records" ;;
        *) warn "${MAILFROM#*@} is in SES with DKIM status $idst: add the 3 DKIM CNAME records setup-aws.sh prints" ;;
    esac
fi

# --- Console address (ACM, us-east-1) -------------------------------------------------------
section "Console address"
if [[ -z $DOMAIN ]]; then
    echo "  (no --domain given: the console uses its CloudFront address, https://dxxxx.cloudfront.net/)"
else
    c=$(command aws --region us-east-1 ${AWSP:+--profile "$AWSP"} acm list-certificates \
        --certificate-statuses ISSUED PENDING_VALIDATION \
        --query "CertificateSummaryList[?DomainName=='$DOMAIN'].[Status] | [0]" --output text 2>&1) || c="ERR $c"
    case "$c" in
        ISSUED) ok "ACM certificate for $DOMAIN is issued (us-east-1)" ;;
        PENDING_VALIDATION) warn "ACM certificate for $DOMAIN is waiting for its DNS record" ;;
        None|"") ok "no certificate for $DOMAIN yet: setup-aws.sh asks ACM for one and prints the record to add" ;;
        ERR*) warn "could not list ACM certificates in us-east-1: $(head -1 <<<"${c#ERR }")" ;;
        *) warn "ACM: $c" ;;
    esac
fi

# --- The Macs' certificate authority -----------------------------------------------------
section "Certificate authority for the Macs"
if [[ -z $CACERT ]]; then
    echo "  (no --ca-cert given: first run needs it, or --pilot-ca for a few Macs without MDM)"
elif [[ ! -f $CACERT ]]; then
    fail "$CACERT not found"
elif grep -q "PRIVATE KEY" "$CACERT"; then
    fail "$CACERT holds a private key: give the public certificate only"
elif ! openssl x509 -in "$CACERT" -noout 2>/dev/null; then
    fail "$CACERT is not a PEM certificate (a .cer in DER form: openssl x509 -inform der -in ca.cer -out ca.pem)"
else
    subj=$(openssl x509 -in "$CACERT" -noout -subject -nameopt multiline | sed -n 's/^ *commonName *= *//p')
    ok "PEM certificate, common name: ${subj:-none}"
    echo "        (use exactly this as make-setup.sh --issuer)"
    if grep -q "CA:TRUE" <<<"$(openssl x509 -in "$CACERT" -noout -text 2>/dev/null)"; then ok "it is a CA certificate"; else fail "basicConstraints CA:TRUE missing: this is not a CA certificate"; fi
    if openssl x509 -in "$CACERT" -noout -checkend $((90 * 86400)) >/dev/null; then ok "valid for at least 90 more days"; else warn "expires within 90 days: $(openssl x509 -in "$CACERT" -noout -enddate)"; fi
    n=$(grep -c "BEGIN CERTIFICATE" "$CACERT")
    [[ $n -gt 1 ]] && warn "$n certificates in the file: give only the issuing CA (the one that signs the Macs' certificates)"
fi

# --- Permissions ---------------------------------------------------------------------------
section "Permissions (IAM policy simulator, read-only)"
PRINCIPAL=""
case "$ARN" in
    arn:aws:iam::*:user/*|arn:aws:iam::*:role/*) PRINCIPAL=$ARN ;;
    arn:aws:sts::*:assumed-role/*)
        role=$(cut -d/ -f2 <<<"$ARN")
        PRINCIPAL=$(aws_ iam get-role --role-name "$role" --query Role.Arn --output text 2>/dev/null || echo "") ;;
esac
ACTIONS="cloudformation:CreateStack cloudformation:UpdateStack cloudformation:CreateChangeSet cloudformation:ExecuteChangeSet
iam:CreateRole iam:PutRolePolicy iam:AttachRolePolicy iam:PassRole
s3:CreateBucket s3:PutBucketPolicy s3:PutLifecycleConfiguration s3:PutObject
lambda:CreateFunction lambda:AddPermission events:PutRule events:PutTargets logs:CreateLogGroup
glue:CreateDatabase glue:CreateTable athena:CreateWorkGroup
apigateway:POST dynamodb:CreateTable dynamodb:PutItem secretsmanager:CreateSecret
ses:CreateEmailIdentity ses:SendEmail cloudfront:CreateDistribution cloudfront:CreateOriginAccessControl
cloudfront:CreateResponseHeadersPolicy cloudfront:CreateInvalidation acm:RequestCertificate
rolesanywhere:CreateTrustAnchor rolesanywhere:CreateProfile"
if [[ -z $PRINCIPAL ]]; then
    warn "cannot simulate for $ARN (federated or SSO user without iam:GetRole): skipped"
else
    # shellcheck disable=SC2086  # one action per word
    denied=$(aws_ iam simulate-principal-policy --policy-source-arn "$PRINCIPAL" --action-names $ACTIONS \
        --query "EvaluationResults[?EvalDecision!='allowed'].EvalActionName" --output text 2>&1)
    if [[ $? -ne 0 ]]; then
        warn "simulator not available to you ($(head -1 <<<"$denied")): skipped"
    elif [[ -z $denied || $denied == None ]]; then
        ok "all $(wc -w <<<"$ACTIONS" | tr -d ' ') sample actions allowed for $PRINCIPAL"
    else
        fail "not allowed: $(tr '\t' ' ' <<<"$denied")"
        echo "        Use the policy in INSTALL-AWS.md (Prerequisites, step 2), or an administrator role."
    fi
fi

echo
echo "Result: $PASS ok, $WARN warnings, $FAIL failed. Nothing was changed."
[[ $FAIL -eq 0 ]]
