#!/bin/bash
# Monthly: keeps Fleet Manager on the newest AWS Lambda runtimes and reports what else is behind.
#
#   bash metrics/check-latest.sh [--stack system-sentinel] [--region af-south-1] [--aws-profile P] [--report-only]
#   bash metrics/check-latest.sh --smoke     only the after-deploy checks, on the live stack
#   --push   for the monthly job's own copy (scheduled jobs cannot read ~/Desktop): starts from
#            origin's branch and pushes a good upgrade there; git pull in your copy to get it.
#
# Upgrades by itself (and redeploys the stack, keeping every parameter as it is):
#   - Lambda runtimes in template.yaml: the newest python3.x and nodejsNN.x on AWS's runtime page.
#     After the deploy it checks the console loads, sign-in answers and the merge job runs; if
#     any check fails it puts the old runtimes back and deploys again. A good upgrade is
#     committed on this branch, not pushed.
# Reports only (changing these needs a person, or touches other work):
#   - Terraform providers (main.tf takes the newest at every init), the Terraform CLI,
#     Swift, and the CloudScale website's npm packages.
# The report goes to ~/Library/Logs/SystemSentinel/latest-YYYY-MM.md and a notification.
set -uo pipefail
cd "$(dirname "$0")"
STACK=system-sentinel REGION=af-south-1 AWSP="" ONLY=0 SMOKE=0 PUSH=0
while [[ $# -gt 0 ]]; do
    case $1 in
        --stack) STACK=$2; shift 2 ;;
        --region) REGION=$2; shift 2 ;;
        --aws-profile) AWSP=$2; shift 2 ;;
        --report-only) ONLY=1; shift ;;
        --smoke) SMOKE=1; shift ;;
        --push) PUSH=1; shift ;;
        *) echo "unknown option $1" >&2; exit 2 ;;
    esac
done
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH" AWS_REGION=$REGION
if (( PUSH )); then
    br=$(git rev-parse --abbrev-ref HEAD)
    git fetch -q origin "$br" && git reset -q --hard "origin/$br" || { echo "could not update from origin" >&2; exit 1; }
fi
[[ -n $AWSP ]] && export AWS_PROFILE=$AWSP
LOGDIR=~/Library/Logs/SystemSentinel; mkdir -p "$LOGDIR"
R="$LOGDIR/latest-$(date +%Y-%m).md"
WEBSITE=~/Desktop/github/raspberry-pis/CloudScaleConsulting
headline=()
say() { echo "$*" >> "$R"; }
: > "$R"
say "# Latest versions check, $(date '+%d %b %Y %H:%M')"
say ""
say "| Component | In use | Latest | Result |"
say "|---|---|---|---|"

# --- Lambda runtimes -----------------------------------------------------------------------
page=$(curl -fsS --max-time 30 https://docs.aws.amazon.com/lambda/latest/dg/lambda-runtimes.html || true)
latest_py=$(grep -oE 'python3\.[0-9]+' <<< "$page" | sort -uV | tail -1)
latest_node=$(grep -oE 'nodejs[0-9]+\.x' <<< "$page" | sort -uV | tail -1)
have_py=$(grep -oE 'Runtime: python3\.[0-9]+' template.yaml | awk '{print $2}' | sort -uV | tail -1)
have_node=$(grep -oE 'Runtime: nodejs[0-9]+\.x' template.yaml | awk '{print $2}' | sort -uV | tail -1)

smoke() {
    local site code fn out
    site=$(aws cloudformation describe-stacks --stack-name "$STACK" --query "Stacks[0].Outputs[?OutputKey=='ConsoleURL'].OutputValue" --output text)
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 30 "$site"); [[ $code == 200 ]] || { echo "console $code"; return 1; }
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 30 "${site}auth/me"); [[ $code == 401 ]] || { echo "auth/me $code"; return 1; }
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 30 "${site}api/fleet"); [[ $code == 401 ]] || { echo "api $code"; return 1; }
    fn=$(aws cloudformation describe-stack-resource --stack-name "$STACK" --logical-resource-id MergeFunction --query StackResourceDetail.PhysicalResourceId --output text)
    out=$(mktemp); aws lambda invoke --function-name "$fn" --payload '{}' --cli-binary-format raw-in-base64-out "$out" --query FunctionError --output text > "$out.err" 2>&1
    grep -q None "$out.err" || { echo "merge job: $(head -c 200 "$out")"; rm -f "$out" "$out.err"; return 1; }
    rm -f "$out" "$out.err"
}

deploy() {
    local T bucket
    T=$(mktemp -d)
    bucket="system-sentinel-deploy-$(aws sts get-caller-identity --query Account --output text)-$REGION"
    find lambda -name __pycache__ -type d -prune -exec rm -rf {} +
    aws cloudformation package --template-file template.yaml --s3-bucket "$bucket" --s3-prefix "$STACK" \
        --output-template-file "$T/packaged.yaml" >/dev/null &&
    aws cloudformation deploy --stack-name "$STACK" --template-file "$T/packaged.yaml" --capabilities CAPABILITY_IAM \
        --no-fail-on-empty-changeset >/dev/null
    local rc=$?; rm -rf "$T"; return $rc
}

if (( SMOKE )); then if why=$(smoke); then echo "smoke checks pass"; exit 0; else echo "smoke checks fail: $why"; exit 1; fi; fi

if [[ -z $latest_py || -z $latest_node ]]; then
    say "| Lambda runtimes | $have_py, $have_node | ? | Could not read AWS's runtime page |"
    headline+=("could not check Lambda runtimes")
elif [[ $latest_py == "$have_py" && $latest_node == "$have_node" ]]; then
    say "| Lambda runtimes | $have_py, $have_node | same | ✅ Up to date |"
elif (( ONLY )); then
    say "| Lambda runtimes | $have_py, $have_node | $latest_py, $latest_node | ⚠️ Behind (report only) |"
    headline+=("Lambda runtimes behind")
else
    cp template.yaml /tmp/ss-template.before
    sed -i '' -E "s/Runtime: python3\.[0-9]+/Runtime: $latest_py/; s/Runtime: nodejs[0-9]+\.x/Runtime: $latest_node/" template.yaml
    if deploy && why=$(smoke); then
        git add template.yaml && git commit -q -m "Fleet Manager: Lambda runtimes $latest_py and $latest_node (monthly check)"
        pushed="committed (not pushed)"
        (( PUSH )) && { git push -q origin HEAD && pushed="committed and pushed: git pull to get it" || pushed="committed, PUSH FAILED"; }
        say "| Lambda runtimes | $have_py, $have_node | $latest_py, $latest_node | ✅ Upgraded, deployed, checked, $pushed |"
        headline+=("upgraded Lambda to $latest_py / $latest_node")
    else
        why=${why:-deploy failed}
        cp /tmp/ss-template.before template.yaml
        if deploy && smoke >/dev/null; then back="put back and working"; else back="PUT BACK BUT CHECKS FAIL: look now"; fi
        say "| Lambda runtimes | $have_py, $have_node | $latest_py, $latest_node | ❌ Upgrade failed ($why); old runtimes $back |"
        headline+=("Lambda upgrade failed, $back")
    fi
fi

# --- Terraform -----------------------------------------------------------------------------
for p in aws archive; do
    v=$(curl -fsS --max-time 20 "https://registry.terraform.io/v1/providers/hashicorp/$p" | python3 -c 'import json,sys;print(json.load(sys.stdin)["version"])' 2>/dev/null)
    say "| Terraform provider $p | newest at each init (>= in main.tf) | ${v:-?} | ✅ Taken automatically |"
done
tf_have=$(terraform version -json 2>/dev/null | python3 -c 'import json,sys;print(json.load(sys.stdin)["terraform_version"])' 2>/dev/null)
tf_new=$(curl -fsS --max-time 20 https://checkpoint-api.hashicorp.com/v1/check/terraform | python3 -c 'import json,sys;print(json.load(sys.stdin)["current_version"])' 2>/dev/null)
if [[ -n $tf_have && $tf_have == "$tf_new" ]]; then say "| Terraform CLI | $tf_have | $tf_new | ✅ Up to date |"
else say "| Terraform CLI | ${tf_have:-not installed} | ${tf_new:-?} | ⚠️ Run: brew upgrade terraform |"; headline+=("Terraform $tf_new out"); fi

# --- Swift ---------------------------------------------------------------------------------
sw_have=$(swift --version 2>/dev/null | grep -oE 'Swift version [0-9.]+' | awk '{print $3}')
sw_new=$(curl -fsS --max-time 20 https://api.github.com/repos/swiftlang/swift/releases/latest | python3 -c 'import json,sys;print(json.load(sys.stdin)["tag_name"].split("-")[1])' 2>/dev/null)
if [[ -n $sw_have && -n $sw_new && $sw_have == "$sw_new"* ]]; then say "| Swift (Xcode) | $sw_have | $sw_new | ✅ Up to date |"
else say "| Swift (Xcode) | ${sw_have:-?} | ${sw_new:-?} | ⚠️ Update Xcode from the App Store when it ships it |"; fi

# --- Website packages ----------------------------------------------------------------------
# A scheduled job may not read ~/Desktop (macOS privacy), and npm then waits for ever.
if cat "$WEBSITE/package.json" >/dev/null 2>&1; then
    n=$(cd "$WEBSITE" && { perl -e 'alarm 180; exec @ARGV' npm outdated --json 2>/dev/null || true; } | python3 -c 'import json,sys;t=sys.stdin.read().strip();print(len(json.loads(t)) if t else 0)' 2>/dev/null); n=${n:-?}
    if [[ $n == 0 ]]; then say "| Website npm packages | - | - | ✅ Up to date |"
    else say "| Website npm packages | $n behind | - | ⚠️ Run npm outdated in CloudScaleConsulting |"; headline+=("$n website packages behind"); fi
else
    say "| Website npm packages | - | - | Not checked: this job cannot read ~/Desktop. Run npm outdated in CloudScaleConsulting |"
fi

say ""
say "Lambda runtimes are upgraded by this check; the rest it only reports."
msg=$(IFS=,; echo "${headline[*]:-everything up to date}"); msg=${msg//,/, }
osascript -e "display notification \"${msg//\"/}\" with title \"Fleet Manager latest versions\" subtitle \"Report: $R\"" 2>/dev/null || true
cat "$R"
