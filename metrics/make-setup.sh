#!/bin/bash
# Makes the setup files that turn fleet metrics on: the settings profile every Mac needs, and
# either per-Mac certificate profiles (pilot, no MDM) or the steps for an MDM to issue them.
#
#   # Pilot: a few Macs without MDM. Makes or reuses a pilot authority, one profile per serial.
#   bash metrics/make-setup.sh --stack system-sentinel-metrics-test --aws-profile personal \
#       --region af-south-1 --pilot C02ABC123 FVFXYZ789
#
#   # Estate: the MDM issues each Mac's certificate (name = serial number).
#   bash metrics/make-setup.sh --stack NAME --aws-profile P --region R \
#       --mdm intune --issuer "Name of the MDM's issuing CA"
#
#   Without --stack, give --bucket --trust-anchor --profile-arn --role yourself.
#
# Reads the stack's outputs; changes nothing in AWS. Writes dist/metrics-setup/.
# The pilot authority's key stays in ~/.system-sentinel-metrics-ca (or --ca DIR), never in
# the repo. Per-Mac profiles hold that Mac's private key: send each only to its owner, and
# delete it once installed.
set -euo pipefail
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"   # for --help, after the cd below
cd "$(dirname "$0")/.."

BUNDLE="consulting.cloudscale.systemsentinel"
STACK="" AWSP="" REGION="" BUCKET="" ANCHOR="" PROFILE="" ROLE="" ISSUER="" MDM=""
CA="$HOME/.system-sentinel-metrics-ca" OUT="dist/metrics-setup" ORG="Your organisation"
CERT_DAYS=90
SERIALS=()
die() { echo "!! $*" >&2; exit 1; }
while [[ $# -gt 0 ]]; do
    case "$1" in
        --stack) STACK=$2; shift 2 ;;
        --aws-profile) AWSP=$2; shift 2 ;;
        --region) REGION=$2; shift 2 ;;
        --bucket) BUCKET=$2; shift 2 ;;
        --trust-anchor) ANCHOR=$2; shift 2 ;;
        --profile-arn) PROFILE=$2; shift 2 ;;
        --role) ROLE=$2; shift 2 ;;
        --issuer) ISSUER=$2; shift 2 ;;
        --mdm) MDM=$2; shift 2 ;;
        --ca) CA=$2; shift 2 ;;
        --out) OUT=$2; shift 2 ;;
        --org) ORG=$2; shift 2 ;;
        --days) CERT_DAYS=$2; shift 2 ;;
        --pilot) shift; while [[ $# -gt 0 && $1 != --* ]]; do SERIALS+=("$1"); shift; done ;;
        -h|--help) awk 'NR > 1 && /^set -euo/ { exit } NR > 1' "$SELF"; exit 0 ;;
        *) die "unknown option $1" ;;
    esac
done
[[ -n $REGION ]] || die "--region is required"
[[ ${#SERIALS[@]} -gt 0 || -n $MDM ]] || die "give --pilot SERIAL... or --mdm jamf|intune|kandji|mosyle|workspaceone|other"
[[ ${#SERIALS[@]} -gt 0 && -n $MDM ]] && die "--pilot and --mdm are separate setups; pick one"

if [[ -n $STACK ]]; then
    A=(--region "$REGION"); [[ -n $AWSP ]] && A+=(--profile "$AWSP")
    o() { aws cloudformation describe-stacks "${A[@]}" --stack-name "$STACK" \
            --query "Stacks[0].Outputs[?OutputKey=='$1'].OutputValue" --output text; }
    BUCKET=$(o BucketName); ANCHOR=$(o TrustAnchorArn); PROFILE=$(o ProfileArn); ROLE=$(o RoleArn)
fi
for v in BUCKET ANCHOR PROFILE ROLE; do [[ -n ${!v} && ${!v} != None ]] || die "missing $v (use --stack, or --bucket --trust-anchor --profile-arn --role)"; done
[[ $ANCHOR == arn:aws:rolesanywhere:$REGION:* ]] || die "trust anchor is not in $REGION: $ANCHOR"
[[ $PROFILE == arn:aws:rolesanywhere:$REGION:* ]] || die "profile is not in $REGION: $PROFILE"
[[ $ROLE == arn:aws:iam::* ]] || die "not a role ARN: $ROLE"
for s in ${SERIALS[@]+"${SERIALS[@]}"}; do [[ $s =~ ^[A-Z0-9]{8,14}$ ]] || die "not a Mac serial number: $s"; done

xml() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g'; }
uuid() { uuidgen; }
mkdir -p "$OUT"; chmod 700 "$OUT"

# --- Pilot authority ---------------------------------------------------------------------
if [[ ${#SERIALS[@]} -gt 0 ]]; then
    ISSUER="System Sentinel Pilot CA"
    mkdir -p "$CA"; chmod 700 "$CA"
    if [[ ! -f $CA/ca.key ]]; then
        (umask 077; openssl req -x509 -newkey rsa:3072 -sha256 -nodes -days 365 -keyout "$CA/ca.key" -out "$CA/ca.pem" \
            -subj "/CN=$ISSUER" -addext "basicConstraints=critical,CA:true,pathlen:0" \
            -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null)
        echo "== new pilot authority in $CA (keep ca.key private; back it up like the signing keys)"
    fi
    [[ "$(openssl x509 -in "$CA/ca.pem" -noout -subject -nameopt multiline | sed -n 's/^ *commonName *= *//p')" == "$ISSUER" ]] \
        || die "$CA/ca.pem is not the pilot authority"
    openssl x509 -in "$CA/ca.pem" -noout -checkend $((CERT_DAYS * 86400)) >/dev/null \
        || die "pilot authority expires within $CERT_DAYS days; move $CA aside to make a new one"
    cp "$CA/ca.pem" "$OUT/trust-anchor-ca.pem"
fi
[[ -n $ISSUER ]] || die "--issuer is required with --mdm: the common name of the CA that issues the Macs' certificates"

# --- Settings payload (every Mac) --------------------------------------------------------
settings_payload() {
    cat <<EOF
        <dict>
            <key>PayloadType</key><string>$BUNDLE</string>
            <key>PayloadVersion</key><integer>1</integer>
            <key>PayloadIdentifier</key><string>$BUNDLE.metrics.settings</string>
            <key>PayloadUUID</key><string>$(uuid)</string>
            <key>PayloadDisplayName</key><string>System Sentinel fleet metrics</string>
            <key>MetricsBucket</key><string>$(xml "$BUCKET")</string>
            <key>MetricsRegion</key><string>$(xml "$REGION")</string>
            <key>MetricsTrustAnchorARN</key><string>$(xml "$ANCHOR")</string>
            <key>MetricsProfileARN</key><string>$(xml "$PROFILE")</string>
            <key>MetricsRoleARN</key><string>$(xml "$ROLE")</string>
            <key>MetricsCertificateIssuer</key><string>$(xml "$ISSUER")</string>
            <!-- Data collection controls (docs/ENTERPRISE.md). These are the defaults. -->
            <key>MetricsCollectApps</key><true/>
            <key>MetricsCollectCrashes</key><true/>
            <key>MetricsCollectNetwork</key><true/>
            <key>MetricsCollectStorageScan</key><true/>
            <key>MetricsAnonymous</key><false/>
            <!-- With MetricsAnonymous true, set a secret of your own:
            <key>MetricsAnonymousSalt</key><string>a long random string</string> -->
            <key>MetricsUploadMinutes</key><integer>2</integer>
            <key>MetricsQueueDays</key><integer>7</integer>
        </dict>
EOF
}
profile() { # identifier, display name, description, payloads...
    local id=$1 name=$2 desc=$3; shift 3
    cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<!-- Made by metrics/make-setup.sh -->
<plist version="1.0">
<dict>
    <key>PayloadType</key><string>Configuration</string>
    <key>PayloadVersion</key><integer>1</integer>
    <key>PayloadIdentifier</key><string>$id</string>
    <key>PayloadUUID</key><string>$(uuid)</string>
    <key>PayloadDisplayName</key><string>$(xml "$name")</string>
    <key>PayloadDescription</key><string>$(xml "$desc")</string>
    <key>PayloadOrganization</key><string>$(xml "$ORG")</string>
    <key>PayloadScope</key><string>System</string>
    <key>PayloadContent</key>
    <array>
EOF
    printf '%s\n' "$@"
    cat <<EOF
    </array>
</dict>
</plist>
EOF
}
DESC="Turns on System Sentinel fleet metrics: every 2 minutes while the Mac is in use it sends its performance figures (nothing while locked or logged out; no web addresses, file names, window titles or Wi-Fi names) to $BUCKET."
SETTINGS="$OUT/SystemSentinel-Metrics.mobileconfig"
profile "$BUNDLE.metrics" "System Sentinel fleet metrics" "$DESC" "$(settings_payload)" > "$SETTINGS"
plutil -lint -s "$SETTINGS"
echo "== $SETTINGS"

# --- Pilot: one profile per Mac, settings plus its certificate ----------------------------
if [[ ${#SERIALS[@]} -gt 0 ]]; then
    mkdir -p "$OUT/pilot"; chmod 700 "$OUT/pilot"
    T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
    for s in "${SERIALS[@]}"; do
        (umask 077
         openssl req -newkey rsa:2048 -nodes -keyout "$T/$s.key" -out "$T/$s.csr" -subj "/CN=$s" 2>/dev/null
         openssl x509 -req -in "$T/$s.csr" -CA "$CA/ca.pem" -CAkey "$CA/ca.key" -sha256 -days "$CERT_DAYS" \
             -set_serial "0x$(openssl rand -hex 16)" -out "$T/$s.pem" -extfile <(printf '%s\n' \
             "basicConstraints=critical,CA:false" "keyUsage=critical,digitalSignature" "extendedKeyUsage=clientAuth" \
             "subjectKeyIdentifier=hash" "authorityKeyIdentifier=keyid") 2>/dev/null)
        PW=$(openssl rand -hex 16)
        # -legacy: macOS cannot read the newer PKCS#12 encryption.
        openssl pkcs12 -export -legacy -inkey "$T/$s.key" -in "$T/$s.pem" -name "System Sentinel $s" \
            -out "$T/$s.p12" -passout "pass:$PW"
        CERT=$(cat <<EOF
        <dict>
            <key>PayloadType</key><string>com.apple.security.pkcs12</string>
            <key>PayloadVersion</key><integer>1</integer>
            <key>PayloadIdentifier</key><string>$BUNDLE.metrics.identity</string>
            <key>PayloadUUID</key><string>$(uuid)</string>
            <key>PayloadDisplayName</key><string>System Sentinel metrics certificate ($s)</string>
            <key>PayloadCertificateFileName</key><string>$s.p12</string>
            <key>Password</key><string>$PW</string>
            <key>AllowAllAppsAccess</key><true/>
            <key>KeyIsExtractable</key><false/>
            <key>PayloadContent</key>
            <data>$(base64 < "$T/$s.p12" | tr -d '\n')</data>
        </dict>
EOF
)
        F="$OUT/pilot/SystemSentinel-Metrics-$s.mobileconfig"
        (umask 077; profile "$BUNDLE.metrics" "System Sentinel fleet metrics" \
            "$DESC Only for the Mac with serial number $s; it holds that Mac's private key." \
            "$(settings_payload)" "$CERT" > "$F")
        plutil -lint -s "$F"
        # Check what went in: the identity opens with the password, chains to the authority, names the serial.
        plutil -extract PayloadContent.1.PayloadContent raw -o - "$F" | base64 -d > "$T/check.p12"
        openssl pkcs12 -in "$T/check.p12" -passin "pass:$PW" -nokeys -legacy 2>/dev/null | openssl x509 -out "$T/check.pem"
        openssl verify -CAfile "$CA/ca.pem" -purpose sslclient "$T/check.pem" >/dev/null || die "certificate for $s does not verify"
        [[ "$(openssl x509 -in "$T/check.pem" -noout -subject -nameopt multiline | sed -n 's/^ *commonName *= *//p')" == "$s" ]] || die "wrong name for $s"
        rm -f "$T/$s".* "$T"/check.*
        echo "== $F (until $(date -v+"${CERT_DAYS}"d +%Y-%m-%d))"
    done
fi

# --- Steps ---------------------------------------------------------------------------------
case "$MDM" in
    jamf) VAR='$SERIALNUMBER'; WHERE='Computers → Configuration Profiles → New. Upload SystemSentinel-Metrics.mobileconfig. For the certificate, add a SCEP (or AD CS) payload in a second profile; tick "Allow all apps access"' ;;
    intune) VAR='{{SerialNumber}}'; WHERE='Devices → macOS → Configuration → Create → Templates → Custom: upload SystemSentinel-Metrics.mobileconfig, channel Device. For the certificate: a Trusted certificate profile for the issuing CA, then a SCEP certificate profile (or Cloud PKI), channel Device, key usage Digital signature, extended key usage Client Authentication (1.3.6.1.5.5.7.3.2), "Allow all apps access to private key" on' ;;
    kandji) VAR='$SERIAL_NUMBER (check the list of profile variables in Kandji/Iru)'; WHERE='Library → Add new → Custom Profile: upload SystemSentinel-Metrics.mobileconfig. For the certificate: a SCEP Library item, "Allow all apps access" on' ;;
    mosyle) VAR='%SerialNumber% (check the list of profile variables in Mosyle)'; WHERE='Management → Custom Profiles: upload SystemSentinel-Metrics.mobileconfig. For the certificate: Certificates → SCEP, "Allow all apps access" on' ;;
    workspaceone) VAR='{DeviceSerialNumber}'; WHERE='Resources → Profiles → Add → macOS → Device: Custom Settings with the contents of SystemSentinel-Metrics.mobileconfig'"'"'s inner payload. For the certificate: a SCEP payload from a Certificate Authority set up under Enterprise Integration, "Allow all apps access" on' ;;
    other|"") VAR='the MDM'"'"'s variable for the serial number'; WHERE='Upload SystemSentinel-Metrics.mobileconfig as a custom profile at device level. Add a SCEP or ACME certificate payload' ;;
    *) die "--mdm must be jamf, intune, kandji, mosyle, workspaceone or other" ;;
esac

STEPS="$OUT/SETUP.md"
{
echo "# System Sentinel fleet metrics: setup"
echo
echo "Made $(date '+%Y-%m-%d %H:%M') by metrics/make-setup.sh."
echo
echo "| Setting | Value |"
echo "|---|---|"
echo "| MetricsBucket | \`$BUCKET\` |"
echo "| MetricsRegion | \`$REGION\` |"
echo "| MetricsTrustAnchorARN | \`$ANCHOR\` |"
echo "| MetricsProfileARN | \`$PROFILE\` |"
echo "| MetricsRoleARN | \`$ROLE\` |"
echo "| MetricsCertificateIssuer | \`$ISSUER\` |"
echo
if [[ ${#SERIALS[@]} -gt 0 ]]; then
cat <<EOF
## Pilot (no MDM)

1. The stack's trust anchor must hold the pilot authority. If the stack was set up with
   \`--pilot-ca\`, it already does. If not, run this once (it replaces the authority there now, so
   Macs with certificates from your MDM's CA stop sending):

       bash metrics/setup-aws.sh ${AWSP:+--aws-profile $AWSP }--region $REGION --stack ${STACK:-STACK} --pilot-ca \\
           (plus the --domain, --mail-from and --time-zone you always use)

2. Send each person only their own file from \`pilot/\` (it holds their Mac's key). Not by
   public link. They double-click it, then System Settings → General → Device Management
   (Profiles on older macOS) → Install, and type their Mac password.
3. They need System Sentinel 1.0.14 or later; 1.0.26 or later to report their internet provider.
4. To stop: they remove the profile in the same place. Nothing is sent without it.

Certificates last $CERT_DAYS days. Run this script again for new ones.

| Mac | File |
|---|---|
EOF
for s in "${SERIALS[@]}"; do echo "| $s | pilot/SystemSentinel-Metrics-$s.mobileconfig |"; done
echo
echo "A Mac's serial number: Apple menu → About This Mac, or \`system_profiler SPHardwareDataType | grep Serial\`."
else
cat <<EOF
## MDM: $MDM

1. **Trust anchor.** The stack's trust anchor must hold the certificate of \`$ISSUER\`
   (public certificate only): \`bash metrics/setup-aws.sh ... --ca-cert issuing-ca.pem\`, with the
   --domain, --mail-from and --time-zone you always use.
2. **Settings.** $WHERE.
3. **Certificate subject:** \`CN=$VAR\`. Exactly the serial, nothing else in the CN. The
   CA must not let a Mac ask for a certificate in another Mac's name.
4. Scope both profiles to the pilot group first.
5. **The app.** System Sentinel 1.0.14 or later on each Mac; 1.0.26 or later to report the
   internet provider (ISP performance page).
6. To stop sending from a Mac or everywhere: remove the settings profile.
EOF
fi
echo
echo "Check on a Mac: \`sudo profiles show -type configuration | grep -A2 Metrics\`, then System Sentinel →"
echo "Settings → Fleet metrics."
} > "$STEPS"
echo "== $STEPS"
