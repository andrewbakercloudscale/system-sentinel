#!/bin/bash
# A throwaway certificate authority and one Mac certificate, in a keychain of their own.
# Nothing touches the login or System keychain. Usage: make-test-ca.sh DIR [DEVICE] [rsa|ec]
set -euo pipefail
D=${1:?folder}; DEV=${2:-TESTMAC01}; KIND=${3:-rsa}
mkdir -p "$D"; chmod 700 "$D"; cd "$D"; umask 077
if [[ ! -f ca.key ]]; then
  openssl req -x509 -newkey rsa:3072 -sha256 -nodes -days 30 -keyout ca.key -out ca.pem -subj "/CN=System Sentinel Test CA" \
    -addext "basicConstraints=critical,CA:true" -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null
fi
if [[ $KIND = ec ]]; then NEW=(-newkey ec -pkeyopt ec_paramgen_curve:prime256v1); else NEW=(-newkey rsa:2048); fi
openssl req "${NEW[@]}" -nodes -keyout "$DEV.key" -out "$DEV.csr" -subj "/CN=$DEV" 2>/dev/null
openssl x509 -req -in "$DEV.csr" -CA ca.pem -CAkey ca.key -sha256 -days 14 -out "$DEV.pem" -extfile <(printf '%s\n' \
  "basicConstraints=critical,CA:false" "keyUsage=critical,digitalSignature" "extendedKeyUsage=clientAuth" \
  "subjectKeyIdentifier=hash" "authorityKeyIdentifier=keyid") 2>/dev/null
PW=$(openssl rand -hex 16); K="$PWD/test.keychain-db"
openssl pkcs12 -export -legacy -inkey "$DEV.key" -in "$DEV.pem" -out "$DEV.p12" -passout "pass:$PW"
[[ -f $K ]] || { security create-keychain -p test "$K"; security set-keychain-settings "$K"; }
security unlock-keychain -p test "$K"
# -A is what an MDM's "Allow all apps access to private key" does. ACL=none leaves it out.
A=(-A); [[ ${ACL:-all} = none ]] && A=()
security import "$DEV.p12" -k "$K" -P "$PW" ${A[@]+"${A[@]}"} >/dev/null
rm -f "$DEV.p12" "$DEV.csr"
echo "$K"
