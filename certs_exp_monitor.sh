#!/bin/bash

[[ "$1" == -debug ]] && DEBUG=true
QUIET=true
SHORTNAME='certs_exp_monitor'
VERSION=1.6.0
limit=90   #number of days till expiration to warn
MYHOSTS=/home/ubuntu/myhosts.txt
ID=12345
GRAFANA_DATA=''
TIMESTAMP=$(date +%s)

red=$(tput setaf 1)
green=$(tput setaf 2)
yellow=$(tput setaf 3)
reset=$(tput sgr0)

function log {
    echo "$*" | logger -t "App $SHORTNAME" -p user.info
    [[ -z "$QUIET" ]] && echo "$*"
    return 0
}

function log_err {
    echo "$*" | logger -t "App $SHORTNAME" -p user.err
    echo "${red}$*${reset}"
    return 0
}

function log_ok {
    echo "$*" | logger -t "App $SHORTNAME" -p user.info
    echo "${green}$*${reset}"
    return 0
}

function debug {
    [[ -n "$DEBUG" ]] && echo "DEBUG: $*"
    return 0
}

function grafana {
    debug "function: grafana ([$1]  [$2]  [$3])"
    local host=$1
    local cert_cn=$2
    local expire_date="$3"
    if [[ "$3" == "-1" ]]; then
        log_err "$host cert problem!"
        expire_epoch=-1
        expire_days=-1
    else
        expire_epoch=$(date --date "$expire_date" +%s)
        expire_days=$(( ($expire_epoch-$now_epoch)/86400 ))
        if (($expire_days < $limit)); then
            log_err "$host $cert_cn valid till $expire_epoch"
            log_err "$host $cert_cn expires in $expire_days days"
        else
            log "$host $cert_cn valid till $expire_epoch"
            log "$host $cert_cn expires in $expire_days days"
        fi
        let expire_epoch*=1000   # this is only for Grafana expecting epoch in miliseconds
    fi
    #sending to Grafana
    cert_cn=$(echo $cert_cn | tr . - | tr \* _ | tr ' ' _)
    GRAFANA_PATH="$ID.$REGION.$APPENV.ubu.$host.certificate.$cert_cn.expire_days"
    GRAFANA_DATA="${GRAFANA_DATA}"$'\n'"${GRAFANA_PATH} ${expire_days} $TIMESTAMP"

    GRAFANA_PATH="$ID.$REGION.$APPENV.ubu.$host.certificate.$cert_cn.expire_ts"
    GRAFANA_DATA="${GRAFANA_DATA}"$'\n'"${GRAFANA_PATH} ${expire_epoch} $TIMESTAMP"
    return 0
}

##########################################################################

now_epoch=$(date +%s)
opshost=$(hostname | tr A-Z a-z)
username=$(id -un)
APPENV="prod"
REGION="ch"
KMIPSERVERS=("keysecure1-prod-ch.intra.net" "keysecure2-prod-ch.intra.net")
[[ $opshost == uat* ]] && APPENV="uat" && REGION="ch" && KMIPSERVERS=("keysecure1-uat-ch.intra.net" "keysecure2-uat-ch.intra.net")
[[ $opshost == dev* ]] && APPENV="dev" && REGION="ea" && KMIPSERVERS=("fortanix-azure-dev.app.hedani.net")
GRAFANA_URL="event-$REGION.intra.net"
GRAFANA_PORT=55555
frontendnode=$(grep frontend1 $MYHOSTS | sed -r 's/\s+/ /g' | cut -f1 -d' ' | tr A-Z a-z)

debug "Starting $0 version $VERSION on $opshost as $username"

for host in $(awk '{print $1}' $MYHOSTS | tr A-Z a-z); do
    # external cert by simulating connection
    if [[ "$host" =~ "haproxy" ]]; then
        debug "===== Looping host $host"
        output=$(echo "" | openssl s_client -connect $host:443 2> /dev/null)
        (($? != 0)) && {
            log_err "Problem with output of: openssl s_client -connect $host:443,  skipping!"
            continue
        }
        cert_cn=$(echo "$output" | openssl x509 -noout -subject | sed -r 's/.*CN=([a-zA-Z0-9.*-]+).*/\1/' - | tr -d '\n')
        debug "cert_cn=$cert_cn"
        expire_date=$(echo "$output" | openssl x509 -noout -enddate | cut -d"=" -f2)
        debug "expire_date=$expire_date"
        grafana $host $cert_cn "$expire_date"

    # internal end external certs from files
    elif [[ "$host" =~ "fwdproxy" ]]; then
        debug "===== Looping host $host"
        certfilenames=$(ssh -qt ubuntu@$host "egrep '(\.pem|\.crt)' /opt/app/nginx/conf/fp-https.conf | sort -u | grep -v 'ca-certificates' | grep -v 'ssl_certificate_key' | awk '{print \$2}' | tr -d ';' | sed -r 's#.*/(.*)#\1#'")
        for line in $certfilenames; do
            certfile=$(echo $line | tr -d '\n' | tr -d '\r')
            debug "certfile=$certfile"
            expire_date=$(ssh -qt ubuntu@$host "sudo openssl x509 -in /opt/app/keys/$certfile -noout -enddate 2>/dev/null")
            #on problem with getting date - set expire_date="-1" to mark it red in Grafana
            [[ -z $expire_date ]] && expire_date="-1" || expire_date=$(echo -n $expire_date | cut -d'=' -f2 | tr -d '\r')
            grafana $host $certfile "$expire_date"
        done

    # KMIP server cert
    elif [[ "$host" =~ "frontend1" ]]; then
        for i in "${!KMIPSERVERS[@]}"; do
            kmipserver=${KMIPSERVERS[$i]}
            debug "===== Checking KMIP server $kmipserver certificate"
            output=$(echo "" | openssl s_client -connect $kmipserver:5696 -showcerts 2> /dev/null)
            [[ "$output" =~ "BEGIN CERTIFICATE" ]] || {
                log_err "Problem with output of: openssl s_client -connect $kmipserver:5696,  skipping!"
                continue
            }
            cert_cn=$(echo "$output" | openssl x509 -noout -subject | sed -r 's/.*CN=([a-zA-Z0-9.*-]+).*/\1/' - | tr -d '\n')
            debug "cert_cn=$cert_cn"
            expire_date=$(echo "$output" | openssl x509 -noout -enddate | cut -d"=" -f2)
            debug "expire_date=$expire_date"
            grafana $host $cert_cn "$expire_date"
        done

    # KMIP client certs from database
    elif [[ "$host" =~ "mysqlc1" ]]; then
        debug "===== Looping host $host"
        keystores=$(ssh -qt ubuntu@$host "sudo mysql -B -N -e \"use keystore; select name from key_keystore where kmip=1\"")
        IFS=$'\n\r'
        for keystorename in $keystores; do
            debug "keystorename=[$keystorename]"
            enc_kmipcert=$(ssh -qt ubuntu@$host "sudo mysql -B -N -e \"use keystore; select credential from key_keystore where name='$keystorename'\"")
            ssh -qt ubuntu@$frontendnode "[[ -f /opt/app/common/src/python/unpack_credential.py ]]"
            (($?==0)) || scp -q /home/ubuntu/certificates/expiry_monitor/unpack_credential.py ubuntu@$frontendnode:/opt/app/common/src/python/
            kmipcert=$(echo "$enc_kmipcert" | ssh -qt ubuntu@$frontendnode "source /opt/app/common/setenv.sh; python /opt/app/common/src/python/unpack_credential.py 2>/dev/null")
            if [[ ! $kmipcert =~ "None" ]]; then
                expire_date=$(echo "$kmipcert" | openssl x509 -noout -enddate | cut -d"=" -f2)
                grafana $frontendnode "$keystorename" "$expire_date"
            fi
        done
        unset IFS
    fi

done

debug "Sending data to Grafana: $GRAFANA_DATA"
if [[ -z $DEBUG ]]; then
    echo "$GRAFANA_DATA" | /bin/nc -w 1 ${GRAFANA_URL} ${GRAFANA_PORT}
    [[ $? == 0 ]] || log_err "Sending to Grafana failed!"
fi

